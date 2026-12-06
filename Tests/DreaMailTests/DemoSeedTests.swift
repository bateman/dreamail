import XCTest
import GRDB

final class DemoSeedTests: XCTestCase {
    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "demoModeEnabled")
        super.tearDown()
    }

    /// `make run` and the label picker's UI tests keep the long list.
    func testDefaultDemoKeepsTheFullLabelList() {
        let full = DemoSeed.labels(environment: [:])
        XCTAssertGreaterThan(full.count, 60, "the picker's filtering needs the long list")
        XCTAssertEqual(DemoSeed.labels(environment: ["DREAMAIL_DEMO_LABELS": "full"]).map(\.id),
                       full.map(\.id))
    }

    /// The UI tests' short list: the labels the demo threads carry and the
    /// ones the tests name, with the ids, names and order of the full list.
    func testTinyDemoIsSmallWithoutTravelFamilyAndFriends() {
        let tiny = DemoSeed.labels(environment: ["DREAMAIL_DEMO_LABELS": "tiny"])
        XCTAssertEqual(tiny.count, 11)
        XCTAssertEqual(Set(tiny.map(\.id)),
                       DemoSeed.smallLabelIds.subtracting(["Label_travel", "Label_family", "Label_friends"]))
        XCTAssertNotNil(tiny.first { $0.id == "Label_vendors_aws" })
    }

    func testSmallDemoKeepsTheLabelsTheThreadsAndTestsUse() throws {
        let (pool, path) = try makeDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertTrue(DemoSeed.activate(pool))
        let threadLabelIds = Set(try pool.read { try String.fetchAll($0, sql: "SELECT labelIds FROM message") }
            .flatMap { $0.split(separator: " ").map(String.init) }
            .filter { $0.hasPrefix("Label_") })
        let full = DemoSeed.labels(environment: [:])
        let small = DemoSeed.labels(environment: ["DREAMAIL_DEMO_LABELS": "small"])
        XCTAssertEqual(Set(small.map(\.id)), DemoSeed.smallLabelIds,
                       "every short-list id exists in the full list")
        XCTAssertTrue(threadLabelIds.isSubset(of: DemoSeed.smallLabelIds),
                      "a demo thread's label is missing: \(threadLabelIds.subtracting(DemoSeed.smallLabelIds))")
        XCTAssertFalse(threadLabelIds.isEmpty)
        for label in small {
            let original = full.first { $0.id == label.id }
            XCTAssertEqual(original?.name, label.name, label.id)
            XCTAssertEqual(original?.order, label.order, label.id)
        }
        XCTAssertEqual(small.map(\.order), small.map(\.order).sorted())
        XCTAssertEqual(small.first { $0.id == "Label_vendors_aws" }?.name, "Vendors/AWS")
    }

    func testDemoCanStartWithoutAccounts() {
        XCTAssertTrue(DemoSeed.canActivate(accountIDs: []))
    }

    func testDemoCanReseedItsOwnFixture() {
        XCTAssertTrue(DemoSeed.canActivate(accountIDs: [DemoSeed.account]))
    }

    func testDemoCannotReplaceARealAccount() {
        XCTAssertFalse(DemoSeed.canActivate(accountIDs: ["person@example.org"]))
        XCTAssertFalse(DemoSeed.canActivate(
            accountIDs: [DemoSeed.account, "person@example.org"]))
    }

    func testVIPsAndGlobalSettingsSurviveDemoEntryAndExit() throws {
        let (pool, path) = try makeDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }
        try pool.write { db in
            try VIPSender(email: "vip@example.org", groupName: "Friends").insert(db)
            try BlockedSender(email: "blocked@example.org").insert(db)
        }

        XCTAssertTrue(DemoSeed.activate(pool))
        XCTAssertTrue(DemoSeed.deactivate(pool))

        let state = try pool.read { db in
            (try VIPSender.fetchAll(db), try BlockedSender.fetchAll(db))
        }
        XCTAssertEqual(state.0.map(\.email), ["vip@example.org"])
        XCTAssertEqual(state.0.first?.groupName, "Friends")
        XCTAssertEqual(state.1.map(\.email), ["blocked@example.org"])
    }

    func testLaunchRecoversPreviouslyMixedDatabaseAndStaleDemoFlag() throws {
        let (pool, path) = try makeDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertTrue(DemoSeed.activate(pool))
        try pool.write { db in
            try Account(id: "person@example.org", displayName: "Real",
                        historyId: nil, lastSyncAt: nil, senderName: "Person").insert(db)
        }

        XCTAssertFalse(DemoSeed.seedIfRequested(pool))

        let ids = try pool.read { try String.fetchAll($0, sql: "SELECT id FROM account") }
        XCTAssertEqual(ids, ["person@example.org"])
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "demoModeEnabled"))
    }

    /// t13 feeds the attachment strip's UI tests: many files, long names. It
    /// is added without moving the earlier messages' ids.
    func testDemoHasAThreadWithManyLongNamedAttachments() throws {
        let (pool, path) = try makeDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertTrue(DemoSeed.activate(pool))
        let (names, firstId, unread) = try pool.read { db in
            (try String.fetchAll(db, sql: """
                SELECT a.filename FROM attachment a JOIN message m ON m.id = a.messageId
                WHERE m.threadId = ? ORDER BY a.id
                """, arguments: ["\(DemoSeed.account):t13"]),
             try String.fetchOne(db, sql: "SELECT id FROM message WHERE threadId = ?",
                                 arguments: ["\(DemoSeed.account):t1"]),
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM message WHERE threadId = ? AND isUnread = 1",
                              arguments: ["\(DemoSeed.account):t13"]) ?? -1)
        }
        XCTAssertEqual(names, DemoSeed.manyAttachmentFiles.map(\.name))
        XCTAssertGreaterThanOrEqual(names.count, 8)
        XCTAssertTrue(names.contains { $0.count > 50 }, "long names to truncate")
        XCTAssertEqual(firstId, "\(DemoSeed.account):m_t1_0", "existing message ids are unchanged")
        XCTAssertEqual(unread, 0, "the new thread adds no unread count")
    }

    /// t15 feeds the superseded-invitation UI test (DEC-156): an invitation
    /// and its update, with ICS bytes the demo serves itself.
    func testDemoHasAnInvitationAndItsUpdate() throws {
        let (pool, path) = try makeDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertTrue(DemoSeed.activate(pool))
        let rows = try pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT m.id, m.date, m.fromHeader, a.gmailAttachmentId, a.filename, a.mimeType, a.size
                FROM attachment a JOIN message m ON m.id = a.messageId
                WHERE m.threadId = ? ORDER BY m.date
                """, arguments: ["\(DemoSeed.account):t15"])
        }
        XCTAssertEqual(rows.count, 2)
        let entries = rows.map { row -> CalendarSupersession.Entry in
            let attachment = AttachmentRow(id: nil, messageId: row["id"],
                                           gmailAttachmentId: row["gmailAttachmentId"],
                                           filename: row["filename"], mimeType: row["mimeType"],
                                           size: row["size"])
            XCTAssertTrue(CalendarInvite.isCalendarAttachment(mimeType: attachment.mimeType,
                                                              filename: attachment.filename))
            let data = DemoSeed.attachmentData(attachment) ?? Data()
            XCTAssertEqual(data.count, attachment.size)
            return .init(messageId: row["id"], date: row["date"], sender: MessageParser.emailAddress(row["fromHeader"]),
                         invites: CalendarInvite.parseAll(data))
        }
        XCTAssertEqual(entries.flatMap(\.invites).map(\.sequence), [0, 1])
        XCTAssertTrue(entries.flatMap(\.invites).allSatisfy(\.isActionable))
        XCTAssertEqual(Array(CalendarSupersession.superseded(entries).values), [.updated])
        XCTAssertNotNil(CalendarSupersession.superseded(entries)[
            .init(messageId: entries[0].messageId, invite: entries[0].invites[0])])
    }

    func testDatabaseReadFailureNeverActivatesDemo() throws {
        let (pool, path) = try makeDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }
        try pool.close()

        XCTAssertFalse(DemoSeed.activate(pool))
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "demoModeEnabled"))
    }

    func testFailedReseedKeepsThePreviousFixtureOffline() throws {
        let (pool, path) = try makeDatabase()
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertTrue(DemoSeed.activate(pool))
        let originalMessageCount = try pool.read { try Int.fetchOne(
            $0, sql: "SELECT COUNT(*) FROM message") ?? 0 }
        try pool.write { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_demo_reseed
                BEFORE INSERT ON account
                WHEN NEW.id = '\(DemoSeed.account)'
                BEGIN
                    SELECT RAISE(FAIL, 'simulated transient write failure');
                END
                """)
        }

        XCTAssertTrue(DemoSeed.seedIfRequested(pool))

        let state = try pool.read { db in
            (try String.fetchAll(db, sql: "SELECT id FROM account"),
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM message") ?? 0)
        }
        XCTAssertEqual(state.0, [DemoSeed.account])
        XCTAssertEqual(state.1, originalMessageCount)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "demoModeEnabled"))
    }

    private func makeDatabase() throws -> (DatabasePool, String) {
        let path = NSTemporaryDirectory() + "dreamail-demo-\(UUID().uuidString).sqlite"
        let pool = try DatabasePool(path: path)
        try AppDatabase.migrator.migrate(pool)
        return (pool, path)
    }
}
