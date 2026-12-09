import XCTest
import GRDB
import Security

/// Fixed Calendar API answers for the panel, outside the main-actor test
/// class so the stub transport's `@Sendable` closures can read them.
private enum PanelFixture {
    static let account = "a@example.com"
    static let start = ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z")!

    static func calendarList(_ items: String) -> String { #"{"items":[\#(items)]}"# }

    static let twoCalendars = calendarList("""
        {"id":"a@example.com","summary":"Me","primary":true,"accessRole":"owner",
         "backgroundColor":"#039BE5","foregroundColor":"#FFFFFF","selected":true},
        {"id":"hidden@example.com","summary":"Off in Google","accessRole":"owner",
         "backgroundColor":"#33b679","selected":false}
        """)

    static let colors = ##"{"calendar":{},"event":{"11":{"background":"#d50000","foreground":"#ffffff"}}}"##

    static func event(_ id: String, hour: Int = 10) -> String {
        """
        {"id":"\(id)","status":"confirmed","summary":"Event \(id)",
         "start":{"dateTime":"2026-12-01T\(String(format: "%02d", hour)):00:00Z"},
         "end":{"dateTime":"2026-12-01T\(String(format: "%02d", hour + 1)):00:00Z"}}
        """
    }

    static func events(_ items: [String]) -> String {
        #"{"timeZone":"UTC","items":[\#(items.joined(separator: ","))]}"#
    }

    static func path(_ request: URLRequest) -> String { request.url?.path ?? "" }
}

/// Mutable answers the stub closures read.
private final class PanelReplies: @unchecked Sendable {
    private let lock = NSLock()
    private var eventBodies: [String] = []
    private var statuses: [Int] = []
    var calendarList = PanelFixture.twoCalendars
    var eventsHeaders: [String: String] = [:]

    /// The next events.list answers, in order; the last one repeats.
    func setEvents(_ bodies: [String], statuses: [Int]? = nil) {
        lock.withLock {
            eventBodies = bodies
            self.statuses = statuses ?? bodies.map { _ in 200 }
        }
    }

    func nextEvents() -> (Int, String) {
        lock.withLock {
            let body = eventBodies.count > 1 ? eventBodies.removeFirst() : (eventBodies.first ?? "{}")
            let status = statuses.count > 1 ? statuses.removeFirst() : (statuses.first ?? 200)
            return (status, body)
        }
    }
}

/// The side panel's data (PR 2 of the plan): window replace, purge on
/// disconnect and account removal, 410 and rate limits, partial grants,
/// the picker's defaults, unified and single views, colours. Hostless:
/// stub transport, Keychain and consent; nothing reaches Google.
@MainActor
final class CalendarPanelDataTests: XCTestCase {
    private let account = PanelFixture.account
    private var window: DateInterval {
        DateInterval(start: PanelFixture.start.addingTimeInterval(-7 * 86_400),
                     end: PanelFixture.start.addingTimeInterval(31 * 86_400))
    }

    private struct Harness {
        let integration: CalendarIntegration
        let db: DatabaseQueue
        let net: CalendarStubTransport
        let replies: PanelReplies
    }

    private func harness(scopes: [String] = CalendarScope.recommended,
                         now: @escaping @MainActor () -> Date = { Date() }) throws -> Harness {
        let db = try DatabaseQueue()
        try AppDatabase.migrator.migrate(db)
        let account = self.account
        try db.write { db in
            try Account(id: account, displayName: account, historyId: nil, lastSyncAt: nil,
                        senderName: "").insert(db)
            try CalendarStore.saveGrant(db, accountId: account, scopes: scopes.joined(separator: " "),
                                        at: Date())
        }
        let net = CalendarStubTransport()
        let replies = PanelReplies()
        replies.setEvents([PanelFixture.events([])])
        net.respond = { request, _ in
            let path = PanelFixture.path(request)
            if path.hasSuffix("/users/me/calendarList") { return (200, replies.calendarList, [:]) }
            if path.hasSuffix("/colors") { return (200, PanelFixture.colors, [:]) }
            if path.hasSuffix("/freeBusy") {
                return (200, """
                    {"calendars":{"a@example.com":{"busy":[{"start":"2026-12-01T13:00:00Z","end":"2026-12-01T14:00:00Z"}]},
                     "room@example.com":{"busy":[{"start":"2026-12-01T15:00:00Z","end":"2026-12-01T16:00:00Z"}]}}}
                    """, [:])
            }
            if path.hasSuffix("/events") {
                let (status, body) = replies.nextEvents()
                return (status, body, status == 200 ? [:] : replies.eventsHeaders)
            }
            return (404, "{}", [:])
        }
        let keychain = CalendarStubKeychain()
        let deps = CalendarIntegration.Dependencies(
            enabled: true, database: { db }, steps: CalendarStubSteps().steps,
            transport: net.transport, readRefreshToken: keychain.reader,
            refresh: { _ in ("access-not-real", 3600) },
            deleteRefreshToken: { _ in errSecSuccess })
        return Harness(integration: CalendarIntegration(dependencies: deps, now: now), db: db,
                       net: net, replies: replies)
    }

    private func events(_ h: Harness) throws -> [CalendarPanelEventRecord] {
        try h.db.read { try CalendarPanelEventRecord.order(Column("eventId")).fetchAll($0) }
    }

    private func count(_ h: Harness, _ table: String) throws -> Int {
        try h.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") ?? -1 }
    }

    private func eventRequests(_ h: Harness) -> [URLRequest] {
        h.net.requests.filter { PanelFixture.path($0).hasSuffix("/events") }
    }

    // MARK: - Migration

    func testMigrationV80AddsTheCacheToAnExistingDatabase() throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q, upTo: "v79")
        let account = self.account
        try q.write { db in
            try Account(id: account, displayName: account, historyId: nil, lastSyncAt: nil,
                        senderName: "").insertIntoEarlierSchema(db)
            XCTAssertFalse(try db.tableExists("calendarPanelEvent"))
        }
        try AppDatabase.migrator.migrate(q)
        try q.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM account"), 1, "rows kept")
            for table in ["calendarPanelCalendar", "calendarPanelEvent"] {
                XCTAssertTrue(try db.tableExists(table), table)
                let keys = try Row.fetchAll(db, sql: "PRAGMA foreign_key_list(\(table))")
                XCTAssertTrue(keys.contains { $0["table"] as String? == "account" }, table)
                XCTAssertEqual(Set(keys.map { $0["on_delete"] as String? }), ["CASCADE"], table)
            }
            let eventKeys = try Row.fetchAll(db, sql: "PRAGMA foreign_key_list(calendarPanelEvent)")
            XCTAssertTrue(eventKeys.contains { $0["table"] as String? == "calendarPanelCalendar" })
        }
    }

    // MARK: - Window and picker

    func testRefreshReplacesTheWindowOfEachShownCalendar() async throws {
        let h = try harness()
        h.replies.setEvents([PanelFixture.events([PanelFixture.event("one"), PanelFixture.event("two", hour: 12)])])
        await h.integration.panelRefresh(accountId: account, window: window, zone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(try events(h).map(\.eventId), ["one", "two"])
        // Only the shown calendar (Google's `selected`) is read.
        XCTAssertEqual(eventRequests(h).count, 1)
        XCTAssertTrue(PanelFixture.path(eventRequests(h)[0]).contains("a@example.com"))
        let query = URLComponents(url: eventRequests(h)[0].url!, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(query.first { $0.name == "singleEvents" }?.value, "true")
        XCTAssertEqual(query.first { $0.name == "fields" }?.value, CalendarClient.panelFields)
        XCTAssertNotNil(query.first { $0.name == "timeMin" })

        // "one" deleted in Google: gone at the next refresh, no tombstone.
        h.replies.setEvents([PanelFixture.events([PanelFixture.event("two", hour: 12)])])
        await h.integration.panelRefresh(accountId: account, window: window, zone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(try events(h).map(\.eventId), ["two"])
        let refreshed = try await h.db.read { try CalendarPanelStore.calendars($0) }.first { $0.shown }
        XCTAssertNotNil(refreshed?.refreshedAt)
    }

    func testPickerDefaultsFollowGoogleAndTheChoiceStaysLocal() async throws {
        let h = try harness()
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        var list = await h.integration.panelCalendars(accountIds: [account])
        XCTAssertEqual(list.map(\.shown), [true, false], "Google's selected is the default")

        // The user shows the second calendar and hides the first.
        await h.integration.setPanelShown(true, calendar: list[1])
        await h.integration.setPanelShown(false, calendar: list[0])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        list = await h.integration.panelCalendars(accountIds: [account])
        XCTAssertEqual(list.map(\.shown), [false, true], "the choice survives a new calendar list")
        XCTAssertTrue(eventRequests(h).last.map(PanelFixture.path)?.contains("hidden@example.com") ?? false)

        // Never written back to Google, nor to the conflicts' choice (DEC-046).
        XCTAssertTrue(h.net.requests.allSatisfy { $0.httpMethod == "GET" })
        let conflicts = try await h.db.read { try CalendarStore.chosenCalendars($0, accountId: self.account) }
        XCTAssertTrue(conflicts.allSatisfy { $0.calendarId != "hidden@example.com" })
    }

    func testHidingACalendarDropsItsCachedEvents() async throws {
        let h = try harness()
        h.replies.setEvents([PanelFixture.events([PanelFixture.event("one")])])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        XCTAssertEqual(try count(h, "calendarPanelEvent"), 1)
        let shown = await h.integration.panelCalendars(accountIds: [account]).filter(\.shown)
        await h.integration.setPanelShown(false, calendar: shown[0])
        XCTAssertEqual(try count(h, "calendarPanelEvent"), 0)
    }

    func testRefreshDropsDetailsTheGrantNoLongerAllows() async throws {
        let h = try harness()
        h.replies.setEvents([PanelFixture.events([PanelFixture.event("one")])])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        // Reconnected with calendar.events unticked: free/busy only.
        let account = self.account
        try await h.db.write { db in
            try CalendarStore.saveGrant(db, accountId: account,
                                        scopes: [CalendarScope.eventsFreeBusy,
                                                 CalendarScope.calendarListReadOnly].joined(separator: " "),
                                        at: Date())
        }
        await h.integration.load(accountId: account)
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        XCTAssertTrue(try events(h).allSatisfy(\.busyOnly), "no title or details left")
    }

    func testOneUnreadableCalendarDoesNotStopTheOthers() async throws {
        let h = try harness()
        h.replies.calendarList = PanelFixture.calendarList("""
            {"id":"gone@example.com","summary":"Gone","accessRole":"reader","selected":true},
            {"id":"a@example.com","summary":"Me","primary":true,"accessRole":"owner","selected":true}
            """)
        h.replies.setEvents(["{}", PanelFixture.events([PanelFixture.event("mine")])], statuses: [404, 200])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        XCTAssertEqual(try events(h).map(\.eventId), ["mine"])
        XCTAssertNotNil(h.integration.panelFailures[account], "the tooltip says one could not be read")
    }

    func testWithoutTheCalendarListTheAccountsPrimaryIsItsOwn() async throws {
        let h = try harness(scopes: [CalendarScope.events, CalendarScope.eventsFreeBusy])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        let calendars = await h.integration.panelCalendars(accountIds: [account])
        XCTAssertEqual(calendars.map(\.calendarId), [account], "never the shared alias \"primary\"")
    }

    func testCalendarNoLongerListedGoesWithItsEvents() async throws {
        let h = try harness()
        h.replies.setEvents([PanelFixture.events([PanelFixture.event("one")])])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        XCTAssertEqual(try count(h, "calendarPanelEvent"), 1)
        h.replies.calendarList = PanelFixture.calendarList("""
            {"id":"other@example.com","summary":"Other","accessRole":"owner","selected":false}
            """)
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        XCTAssertEqual(try count(h, "calendarPanelEvent"), 0)
        XCTAssertEqual(try count(h, "calendarPanelCalendar"), 1)
    }

    // MARK: - Purge

    func testDisconnectPurgesTheCache() async throws {
        let h = try harness()
        h.replies.setEvents([PanelFixture.events([PanelFixture.event("one")])])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        XCTAssertEqual(try count(h, "calendarPanelEvent"), 1)
        let before = h.integration.panelRevision
        try await h.integration.disconnect(accountId: account)
        XCTAssertEqual(try count(h, "calendarPanelEvent"), 0)
        XCTAssertEqual(try count(h, "calendarPanelCalendar"), 0)
        XCTAssertGreaterThan(h.integration.panelRevision, before, "the panel reads again")
        let shown = await h.integration.panelCalendars(accountIds: [account])
        XCTAssertTrue(shown.isEmpty)
    }

    func testAccountRemovalPurgesTheCache() async throws {
        let h = try harness()
        h.replies.setEvents([PanelFixture.events([PanelFixture.event("one")])])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        let account = self.account
        try await h.db.write { db in
            try CalendarStore.forget(db, accountId: account)
            try db.execute(sql: "DELETE FROM account WHERE id = ?", arguments: [account])
        }
        XCTAssertEqual(try count(h, "calendarPanelEvent"), 0)
        XCTAssertEqual(try count(h, "calendarPanelCalendar"), 0)
    }

    func testAccountRowDeleteCascadesAndOrphansAreSwept() throws {
        let h = try harness()
        let account = self.account
        let calendar = CalendarPanelCalendarRecord(
            accountId: account, calendarId: "c", name: "C", colorHex: "#039be5", textHex: nil,
            accessRole: "owner", timeZone: nil, isPrimary: true, googleSelected: true, userShown: nil,
            position: 0, refreshedAt: nil)
        let event = CalendarPanelStore.busyRecord(DateInterval(start: Date(), duration: 3600), index: 0,
                                                  accountId: account, calendar: calendar)
        try h.db.write { db in
            try calendar.insert(db)
            try CalendarPanelStore.replaceWindow(db, accountId: account, calendarId: "c", events: [event],
                                                 at: Date())
        }
        XCTAssertEqual(try count(h, "calendarPanelEvent"), 1)
        // A grant gone without the rows (a crash mid-disconnect): the sweep.
        try h.db.write { db in
            try db.execute(sql: "DELETE FROM calendarGrant")
            try CalendarStore.purgeOrphans(db)
        }
        XCTAssertEqual(try count(h, "calendarPanelEvent"), 0)
        XCTAssertEqual(try count(h, "calendarPanelCalendar"), 0)
        // And the cascade from the account row.
        try h.db.write { db in
            try CalendarStore.saveGrant(db, accountId: account, scopes: "x", at: Date())
            try calendar.insert(db)
            try db.execute(sql: "DELETE FROM account")
        }
        XCTAssertEqual(try count(h, "calendarPanelCalendar"), 0)
    }

    func testNothingIsWrittenBackAfterADisconnect() throws {
        let h = try harness()
        let account = self.account
        try h.db.write { db in
            try CalendarStore.forget(db, accountId: account)
            try CalendarPanelStore.saveCalendarList(db, accountId: account, entries: [
                GCalendarListEntry(id: "c", summary: "C", timeZone: nil, primary: true,
                                   accessRole: "owner", selected: true)], palette: nil)
        }
        XCTAssertEqual(try count(h, "calendarPanelCalendar"), 0)
    }

    /// A disconnect while the window is being read: nothing is written back.
    func testDisconnectDuringARefreshWritesNothing() async throws {
        final class Box: @unchecked Sendable { var integration: CalendarIntegration? }
        let box = Box()
        let db = try DatabaseQueue()
        try AppDatabase.migrator.migrate(db)
        let account = self.account
        try await db.write { db in
            try Account(id: account, displayName: account, historyId: nil, lastSyncAt: nil,
                        senderName: "").insert(db)
            try CalendarStore.saveGrant(db, accountId: account,
                                        scopes: CalendarScope.recommended.joined(separator: " "), at: Date())
        }
        let transport = CalendarTransport { request in
            let path = PanelFixture.path(request)
            var body = "{}"
            if path.hasSuffix("/users/me/calendarList") { body = PanelFixture.twoCalendars }
            if path.hasSuffix("/events") {
                // The user disconnects while Google answers.
                if let integration = box.integration { try await integration.disconnect(accountId: account) }
                body = PanelFixture.events([PanelFixture.event("late")])
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                           headerFields: nil)!
            return (Data(body.utf8), response)
        }
        let deps = CalendarIntegration.Dependencies(
            enabled: true, database: { db }, steps: CalendarStubSteps().steps, transport: transport,
            readRefreshToken: CalendarStubKeychain().reader, refresh: { _ in ("t", 3600) },
            deleteRefreshToken: { _ in errSecSuccess })
        let integration = CalendarIntegration(dependencies: deps)
        box.integration = integration
        await integration.panelRefresh(accountId: account, window: window, zone: .current)
        let rows = try await db.read { db in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM calendarPanelEvent") ?? -1,
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM calendarPanelCalendar") ?? -1)
        }
        XCTAssertEqual(rows.0, 0)
        XCTAssertEqual(rows.1, 0)
    }

    // MARK: - Errors

    func testGoneWipesTheCalendarAndReadsAgainOnce() async throws {
        let h = try harness()
        h.replies.setEvents([PanelFixture.events([PanelFixture.event("old")])])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        let before = eventRequests(h).count
        h.replies.setEvents([#"{"error":{"errors":[{"reason":"fullSyncRequired"}]}}"#,
                             PanelFixture.events([PanelFixture.event("new")])],
                            statuses: [410, 200])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        XCTAssertEqual(eventRequests(h).count - before, 2)
        XCTAssertEqual(try events(h).map(\.eventId), ["new"])
        XCTAssertNil(h.integration.panelFailures[account])
    }

    func testRateLimitPausesTheAccountAndKeepsTheCache() async throws {
        var clock = Date()
        let h = try harness(now: { clock })
        h.replies.setEvents([PanelFixture.events([PanelFixture.event("kept")])])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        h.replies.eventsHeaders = ["Retry-After": "30"]
        h.replies.setEvents(["{}"], statuses: [429])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        XCTAssertEqual(try events(h).map(\.eventId), ["kept"], "the cache stays")
        XCTAssertEqual(h.integration.panelFailures[account], CalendarIntegration.slowDownMessage)

        // Paused: no request until Retry-After has passed.
        let sent = h.net.requests.count
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        XCTAssertEqual(h.net.requests.count, sent)
        clock = clock.addingTimeInterval(31)
        h.replies.setEvents([PanelFixture.events([PanelFixture.event("fresh")])])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        XCTAssertEqual(try events(h).map(\.eventId), ["fresh"])
        XCTAssertNil(h.integration.panelFailures[account])
    }

    func testForbiddenRateLimitBacksOffExponentially() async throws {
        var clock = Date()
        let h = try harness(now: { clock })
        h.replies.setEvents([#"{"error":{"errors":[{"reason":"userRateLimitExceeded"}]}}"#],
                            statuses: [403])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        let first = try XCTUnwrap(h.integration.pausedUntil[account]).timeIntervalSince(clock)
        XCTAssertEqual(first, 2, accuracy: 1.01)
        clock = clock.addingTimeInterval(first + 0.1)
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        let second = try XCTUnwrap(h.integration.pausedUntil[account]).timeIntervalSince(clock)
        XCTAssertEqual(second, 4, accuracy: 1.01)
    }

    func testBackoffIsTruncatedAndHonoursRetryAfter() {
        XCTAssertEqual(CalendarPanelPolling.backoff(attempt: 1, retryAfter: nil, jitter: 0), 2)
        XCTAssertEqual(CalendarPanelPolling.backoff(attempt: 3, retryAfter: nil, jitter: 0.5), 8.5)
        XCTAssertEqual(CalendarPanelPolling.backoff(attempt: 9, retryAfter: nil, jitter: 0), 64)
        XCTAssertEqual(CalendarPanelPolling.backoff(attempt: 9, retryAfter: 120, jitter: 1), 120)
        XCTAssertEqual(CalendarPanelPolling.nextDelay(fraction: -1), 225)
        XCTAssertEqual(CalendarPanelPolling.nextDelay(fraction: 1), 375)
        XCTAssertEqual(CalendarPanelPolling.nextDelay(fraction: 0), 300)
    }

    func testPartialGrantGivesBusyBlocks() async throws {
        // calendar.events unticked at consent: free/busy only.
        let h = try harness(scopes: [CalendarScope.eventsFreeBusy, CalendarScope.calendarListReadOnly])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        XCTAssertTrue(eventRequests(h).isEmpty, "no events.list without calendar.events")
        let busy = try events(h)
        XCTAssertEqual(busy.count, 1)
        XCTAssertTrue(busy[0].busyOnly)
        XCTAssertEqual(busy[0].title, CalendarPanelStore.busyTitle)
        XCTAssertEqual(busy[0].details, "")
    }

    func testFreeBusyOnlyCalendarGivesBusyBlocks() async throws {
        let h = try harness()
        h.replies.calendarList = PanelFixture.calendarList("""
            {"id":"room@example.com","summary":"Room","accessRole":"freeBusyReader","selected":true}
            """)
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        XCTAssertTrue(eventRequests(h).isEmpty)
        XCTAssertEqual(try events(h).map(\.busyOnly), [true])
    }

    // MARK: - Scopes (DEC-112)

    func testNoNewScopeIsAsked() {
        XCTAssertEqual(Set(CalendarScope.recommended),
                       [CalendarScope.eventsFreeBusy, CalendarScope.events, CalendarScope.calendarListReadOnly])
        let grant = CalendarGrant(scopes: Set(CalendarScope.recommended))
        XCTAssertTrue(grant.canListCalendars && grant.canReadEvents && grant.canReadAvailability)
    }

    func testColorsNeedListOrFreeBusyScope() async throws {
        let net = CalendarStubTransport()
        let client = CalendarClient(
            grant: CalendarGrant(scopes: [CalendarScope.events]),
            tokens: CalendarTokenSource(accountId: account, enabled: true,
                                        readRefreshToken: { _ in .value("r") }, refresh: { _ in ("t", 60) }),
            transport: net.transport)
        do {
            _ = try await client.colors()
            XCTFail("colors.get needs calendarlist.readonly or events.freebusy")
        } catch let error as CalendarError {
            XCTAssertEqual(error, .notGranted(.calendarList))
        }
        XCTAssertTrue(net.requests.isEmpty)
    }

    // MARK: - Unified and single views (DEC-109)

    private func row(_ account: String, _ id: String, role: String = "owner", shown: Bool = true)
        -> CalendarPanelCalendarRecord {
        CalendarPanelCalendarRecord(accountId: account, calendarId: id, name: id, colorHex: "#039be5",
                                    textHex: nil, accessRole: role, timeZone: nil, isPrimary: false,
                                    googleSelected: shown, userShown: nil, position: 0, refreshedAt: nil)
    }

    func testUnifiedMergesAndDedupsSingleFilters() {
        let rows = [row("a@x", "a@x"), row("a@x", "team", role: "reader"), row("a@x", "off", shown: false),
                    row("b@x", "b@x"), row("b@x", "team", role: "writer"),
                    row("b@x", "holidays", role: "reader"), row("a@x", "holidays", role: "reader")]
        let order = ["a@x", "b@x"]
        let unified = CalendarPanelMerge.visible(rows, accountOrder: order, scope: nil)
        XCTAssertEqual(Set(unified.map { "\($0.accountId)/\($0.calendarId)" }),
                       ["a@x/a@x", "b@x/b@x", "b@x/team", "a@x/holidays"],
                       "team under the writer; holidays tie → first account in the rail")
        let single = CalendarPanelMerge.visible(rows, accountOrder: order, scope: "a@x")
        XCTAssertEqual(Set(single.map(\.calendarId)), ["a@x", "team", "holidays"],
                       "one account's view: its own calendars, shared ones included")
        // Effective access: an account that reads only busy periods loses
        // the shared calendar to one that reads its events.
        let effective = CalendarPanelMerge.visible(rows, accountOrder: order, scope: nil, readsEvents: ["a@x"])
        XCTAssertEqual(effective.first { $0.calendarId == "team" }?.accountId, "a@x")
        // Accounts no longer in the rail are not drawn.
        XCTAssertTrue(CalendarPanelMerge.visible(rows, accountOrder: ["c@x"], scope: nil).isEmpty)
    }

    // MARK: - Colours

    func testColourMapping() {
        let palette = GColors(calendar: ["7": .init(background: "#42d692", foreground: "#1d1d1d")],
                              event: ["11": .init(background: "#D50000", foreground: "#FFFFFF"),
                                      "bad": .init(background: "red", foreground: nil)])
        let entry = GCalendarListEntry(id: "c", summary: nil, timeZone: nil, primary: nil, accessRole: nil,
                                       backgroundColor: "#9FC6E7", foregroundColor: "#000000", colorId: "7")
        let calendar = CalendarPanelColors.calendar(entry, palette: palette)
        XCTAssertEqual(calendar.background, "#9fc6e7", "backgroundColor supersedes colorId")
        XCTAssertEqual(calendar.foreground, "#000000")
        let byId = CalendarPanelColors.calendar(
            GCalendarListEntry(id: "c", summary: nil, timeZone: nil, primary: nil, accessRole: nil,
                               colorId: "7"), palette: palette)
        XCTAssertEqual(byId.background, "#42d692")
        XCTAssertEqual(CalendarPanelColors.calendar(
            GCalendarListEntry(id: "c", summary: nil, timeZone: nil, primary: nil, accessRole: nil),
            palette: nil).background, CalendarPanelColors.fallbackHex)
        let event = CalendarPanelColors.event(colorId: "11", calendar: calendar, palette: palette)
        XCTAssertEqual(event.background, "#d50000")
        XCTAssertEqual(event.foreground, "#ffffff")
        XCTAssertEqual(CalendarPanelColors.event(colorId: nil, calendar: calendar, palette: palette).background,
                       "#9fc6e7")
        XCTAssertEqual(CalendarPanelColors.event(colorId: "bad", calendar: calendar, palette: palette).background,
                       "#9fc6e7", "an invalid palette value is never used")
        XCTAssertEqual(CalendarPanelColors.event(colorId: "11", calendar: calendar, palette: nil).background,
                       "#9fc6e7", "without the palette, the calendar's colour")
    }

    func testEventColourResolvedAtRefresh() async throws {
        let h = try harness()
        h.replies.setEvents([PanelFixture.events([
            #"{"id":"red","colorId":"11","start":{"dateTime":"2026-12-01T10:00:00Z"},"end":{"dateTime":"2026-12-01T11:00:00Z"}}"#,
            PanelFixture.event("plain")])])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        let byId = Dictionary(uniqueKeysWithValues: try events(h).map { ($0.eventId, $0.colorHex) })
        XCTAssertEqual(byId["red"], "#d50000")
        XCTAssertEqual(byId["plain"], "#039be5")
    }

    // MARK: - Mapping, text and links

    func testRecordIsDisplaySafeAndBounded() throws {
        let data = Data(#"""
            {"id":"e","status":"confirmed","summary":"Hi‮evil","location":"Room\n2",
             "description":"<p>Hello <b>you</b></p><a href=\"https://x.example.com/a\">click</a>&amp;more",
             "organizer":{"email":"org@example.com"},"guestsCanSeeOtherGuests":false,
             "attendees":[{"email":"org@example.com","organizer":true,"responseStatus":"accepted"},
                          {"email":"other@example.com","responseStatus":"declined"},
                          {"email":"me@example.com","self":true,"responseStatus":"tentative"},
                          {"email":"room@resource.example.com","resource":true}],
             "start":{"dateTime":"2026-12-01T10:00:00Z"},"end":{"dateTime":"2026-12-01T11:00:00Z"}}
            """#.utf8)
        let event = try JSONDecoder().decode(GCalendarEvent.self, from: data)
        let calendar = row(account, "c")
        let record = try XCTUnwrap(CalendarPanelStore.record(event, accountId: account, calendar: calendar,
                                                             calendarTimeZone: "UTC", fallback: .current,
                                                             palette: nil))
        XCTAssertEqual(record.title, "Hievil", "bidi override removed")
        XCTAssertEqual(record.location, "Room 2")
        XCTAssertEqual(record.details, "Hello you\nclick (https://x.example.com/a)&more")
        XCTAssertTrue(record.guestsHidden)
        XCTAssertEqual(record.attendeeList.map(\.email), ["me@example.com"],
                       "a hidden guest list keeps only the user")
        XCTAssertEqual(record.selfResponse, "tentative")

        let cancelled = GCalendarEvent(id: "x", status: "cancelled", start: event.start, end: event.end)
        XCTAssertNil(CalendarPanelStore.record(cancelled, accountId: account, calendar: calendar,
                                               calendarTimeZone: nil, fallback: .current, palette: nil))
    }

    func testDescriptionIsPlainTextAndCapped() {
        XCTAssertEqual(CalendarPanelText.plain(#"<a href="https://a.example.com">https://a.example.com</a>"#),
                       "https://a.example.com")
        XCTAssertEqual(CalendarPanelText.plain("a &lt;b&gt; &#65;&#x42; &amp;lt;"), "a <b> AB &lt;")
        XCTAssertEqual(CalendarPanelText.plain("<script>x</script>line<br/>two"), "xline\ntwo")
        // Capped, with the ellipsis `textSafe` adds.
        XCTAssertLessThanOrEqual(CalendarPanelText.plain(String(repeating: "é", count: 9_000))
            .unicodeScalars.count, CalendarPanelStore.maxDetails + 1)
    }

    /// A crafted invitation cannot freeze the app: the parse is linear.
    func testPathologicalDescriptionsParseQuickly() {
        let inputs = [String(repeating: "<", count: 40_000),
                      String(repeating: "<a href='x'>", count: 5_000),
                      String(repeating: "<a href='x'>y</a>", count: 3_000),
                      String(repeating: "&#", count: 20_000)]
        for input in inputs {
            let start = Date()
            _ = CalendarPanelText.plain(input)
            XCTAssertLessThan(Date().timeIntervalSince(start), 1, "\(input.prefix(16))…")
        }
    }

    func testTagStripperKeepsLinksInView() {
        XCTAssertEqual(CalendarPanelText.stripTags(#"see <A HREF='https://a.example.com/x'>here</a>."#),
                       "see here (https://a.example.com/x).")
        XCTAssertEqual(CalendarPanelText.stripTags("<a href=https://b.example.com></a>"),
                       "https://b.example.com")
        XCTAssertEqual(CalendarPanelText.stripTags("1 < 2 and <b>bold</b>"), "1 < 2 and bold",
                       "a < with no > is text")
        XCTAssertEqual(CalendarPanelText.stripTags("a<br>b</p>c"), "a\nb\nc")
    }

    func testDailyLimitPausesTheAccount() {
        let body = Data(#"{"error":{"errors":[{"reason":"dailyLimitExceeded"}]}}"#.utf8)
        XCTAssertEqual(CalendarError.classify(status: 403, body: body, retryAfterHeader: nil),
                       .rateLimited(retryAfter: nil))
    }

    func testTruncatedWindowIsSaid() async throws {
        let h = try harness()
        h.replies.setEvents([#"{"timeZone":"UTC","nextPageToken":"more","items":[\#(PanelFixture.event("one"))]}"#])
        await h.integration.panelRefresh(accountId: account, window: window, zone: .current)
        XCTAssertEqual(eventRequests(h).count, CalendarClient.panelMaxPages)
        XCTAssertEqual(h.integration.panelFailures[account], CalendarIntegration.truncatedMessage)
        let query = URLComponents(url: eventRequests(h)[0].url!, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(query.first { $0.name == "orderBy" }?.value, "startTime")
    }

    func testLinksOnlyWhereSafe() {
        let meet = [GEntryPoint(entryPointType: "video", uri: "https://meet.google.com/abc", label: nil),
                    GEntryPoint(entryPointType: "video", uri: "https://zoom.example.com/j/1", label: nil),
                    GEntryPoint(entryPointType: "phone", uri: "tel:+1-555-0100", label: "+1 555 0100")]
        XCTAssertEqual(CalendarPanelLinks.meetJoin(hangoutLink: nil, entryPoints: meet)?.host, "meet.google.com")
        XCTAssertNil(CalendarPanelLinks.meetJoin(hangoutLink: "http://meet.google.com/abc", entryPoints: []))
        XCTAssertNil(CalendarPanelLinks.meetJoin(hangoutLink: "https://meet.google.com.evil.example/x",
                                                 entryPoints: []))
        XCTAssertEqual(CalendarPanelLinks.otherVideo(entryPoints: meet)?.host, "zoom.example.com")
        XCTAssertEqual(CalendarPanelLinks.phones(entryPoints: meet), ["+1 555 0100"])
        let open = CalendarPanelLinks.googleCalendar("https://www.google.com/calendar/event?eid=abc",
                                                     accountId: "a@example.com")
        XCTAssertEqual(open?.host, "www.google.com")
        XCTAssertTrue(open?.absoluteString.contains("authuser=a@example.com") ?? false)
        XCTAssertNil(CalendarPanelLinks.googleCalendar("https://evil.example/calendar/x", accountId: "a"))
        XCTAssertNil(CalendarPanelLinks.googleCalendar("javascript:alert(1)", accountId: "a"))
    }

    // MARK: - Staleness

    func testStalenessNote() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let time: (Date) -> String = { "T\(Int($0.timeIntervalSince1970))" }
        XCTAssertNil(CalendarPanelStaleness.note(refreshed: [(accountId: "a", at: now.addingTimeInterval(-60))],
                                                 offline: false, now: now, time: time))
        let old = now.addingTimeInterval(-11 * 60)
        let note = CalendarPanelStaleness.note(refreshed: [(accountId: "a", at: now), (accountId: "b", at: old)],
                                               offline: false, now: now, time: time)
        XCTAssertEqual(note?.text, "Updated T\(Int(old.timeIntervalSince1970))")
        XCTAssertEqual(note?.help.components(separatedBy: "\n").count, 2)
        XCTAssertEqual(CalendarPanelStaleness.note(refreshed: [(accountId: "a", at: old)], offline: true, now: now,
                                                   time: time)?.text,
                       "Offline · events as of T\(Int(old.timeIntervalSince1970))")
        XCTAssertEqual(CalendarPanelStaleness.note(refreshed: [(accountId: "a", at: nil)], offline: true, now: now,
                                                   time: time)?.text, "Offline")
    }

    func testWindowIsSevenDaysBackAndThirtyAhead() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 15))!
        let window = CalendarPanelStore.window(around: now, calendar: calendar)
        XCTAssertEqual(window.start, calendar.date(from: DateComponents(year: 2026, month: 11, day: 24)))
        XCTAssertEqual(window.end, calendar.date(from: DateComponents(year: 2027, month: 1, day: 1)))
    }

    // MARK: - Privacy (DEC-113)

    /// Event data reaches no AI context, MCP tool, search index,
    /// notification or log: only the Calendar folder, the migration and the
    /// panel's views name the cache.
    func testOnlyThePanelReadsTheEventCache() throws {
        let allowed: Set<String> = [
            "Sources/DreaMail/Calendar/CalendarClient.swift",
            "Sources/DreaMail/Calendar/CalendarPanelStore.swift",
            "Sources/DreaMail/Calendar/CalendarPanelSync.swift",
            "Sources/DreaMail/Calendar/CalendarPanelEdit.swift",
            // The panel's "This and following" writes (PR 5), split out of
            // CalendarPanelEdit.swift: Calendar folder, panel code.
            "Sources/DreaMail/Calendar/CalendarPanelSplit.swift",
            // Ask AI's create tool (DEC-171) writes through panelCreate,
            // after the user's confirm; it reads no event and logs nothing.
            "Sources/DreaMail/Calendar/CalendarAskAI.swift",
            // Compose's Help me schedule (DEC-188) reads the shown
            // calendars' busy times; it writes nothing and logs nothing.
            "Sources/DreaMail/Calendar/CalendarMeetingTimes.swift",
            "Sources/DreaMail/Calendar/CalendarDayLayout.swift",
            "Sources/DreaMail/Calendar/CalendarStore.swift",
            "Sources/DreaMail/Store/Database.swift",
            "Sources/DreaMail/UI/CalendarPanelView.swift",
            "Sources/DreaMail/UI/CalendarEventPopover.swift",
            "Sources/DreaMail/UI/CalendarEventEditor.swift",
        ]
        let root = ForkIdentityTests.repoRoot
        let sources = root.appendingPathComponent("Sources/DreaMail")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let relative = String(file.path.dropFirst(root.path.count + 1))
            for name in ["calendarPanelEvent", "CalendarPanelEventRecord", "panelEvents(", "panelFetch(",
                         "CalendarEventDraft", "panelCreate(", "panelUpdate(", "panelDelete("]
            where source.contains(name) {
                XCTAssertTrue(allowed.contains(relative), "\(name) in \(relative)")
            }
        }
    }

    /// Nothing in the Calendar folder or the panel's views logs (DEC-113).
    func testCalendarCodeLogsNothing() throws {
        let root = ForkIdentityTests.repoRoot
        let folder = root.appendingPathComponent("Sources/DreaMail/Calendar")
        var paths = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".swift") }.map { "Sources/DreaMail/Calendar/\($0)" }
        paths += ["Sources/DreaMail/UI/CalendarPanelView.swift",
                  "Sources/DreaMail/UI/CalendarEventPopover.swift",
                  "Sources/DreaMail/UI/CalendarEventEditor.swift"]
        XCTAssertTrue(paths.contains("Sources/DreaMail/Calendar/CalendarPanelSync.swift"))
        XCTAssertTrue(paths.contains("Sources/DreaMail/Calendar/CalendarPanelEdit.swift"))
        for path in paths {
            let source = try ForkIdentityTests.repoFile(path)
            for forbidden in ["NSLog", "os_log", "Logger(", "print(", "debugPrint(", "dump(",
                              "PerfMetrics", ".write(to:"] {
                XCTAssertFalse(source.contains(forbidden), "\(forbidden) in \(path)")
            }
            // `DiagnosticLog.token` only vets Google's reason tokens.
            let logged = source.components(separatedBy: "DiagnosticLog.").dropFirst()
                .filter { !$0.hasPrefix("token") }
            XCTAssertTrue(logged.isEmpty, "DiagnosticLog in \(path)")
        }
    }
}
