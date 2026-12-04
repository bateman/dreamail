import XCTest
import AppKit
import GRDB
import Security

/// Fixed Calendar API answers for the panel's writes, outside the main-actor
/// test class so the stub transport's `@Sendable` closures can read them.
private enum EditFixture {
    static let account = "a@example.com"
    static let start = ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z")!

    static func time(_ hour: Int) -> String { "2026-12-01T\(String(format: "%02d", hour)):00:00Z" }

    static let calendarList = #"""
        {"items":[
         {"id":"a@example.com","summary":"Me","primary":true,"accessRole":"owner","backgroundColor":"#039be5","selected":true,"defaultReminders":[{"method":"popup","minutes":10}]},
         {"id":"work@example.com","summary":"Work","accessRole":"owner","backgroundColor":"#33b679","selected":true},
         {"id":"holidays@example.com","summary":"Holidays","accessRole":"reader","backgroundColor":"#f4511e","selected":true}]}
        """#

    static let colors = ##"{"calendar":{},"event":{"11":{"background":"#d50000","foreground":"#ffffff"}}}"##

    static let mine = #","organizer":{"email":"a@example.com","self":true}"#
    static let other = #","organizer":{"email":"o@example.com"}"#

    static func event(_ id: String, hour: Int, _ extra: String = "") -> String {
        #"{"id":"\#(id)","etag":"\"etag-\#(id)\"","status":"confirmed","summary":"Event \#(id)","#
            + #""start":{"dateTime":"\#(time(hour))","timeZone":"Europe/Rome"},"#
            + #""end":{"dateTime":"\#(time(hour + 1))"}\#(extra)}"#
    }

    static let selfGuest = #"{"email":"a@example.com","self":true,"organizer":true,"responseStatus":"accepted"}"#
    static let invitedSelf = #"{"email":"a@example.com","self":true,"responseStatus":"needsAction"}"#

    static let primaryEvents = """
        {"timeZone":"UTC","items":[
        \(event("own", hour: 9, mine + #","attendees":[\#(selfGuest),{"email":"g1@example.com","responseStatus":"needsAction"},{"email":"room@example.com","resource":true,"responseStatus":"accepted"}]"#)),
        \(event("solo", hour: 10, mine)),
        \(event("invited", hour: 11, other + #","attendees":[\#(invitedSelf)]"#)),
        \(event("modifiable", hour: 12, other + #","guestsCanModify":true,"attendees":[\#(invitedSelf),{"email":"g2@example.com"}]"#)),
        \(event("series", hour: 13, mine + ##","recurringEventId":"s""##)),
        \(event("locked", hour: 14, mine + #","locked":true"#)),
        \(event("focus", hour: 15, mine + ##","eventType":"focusTime""##)),
        \(event("rich", hour: 16, mine + ##","description":"Agenda: <b>bold</b>","location":"Room 1""##))
        ]}
        """

    static let holidayEvents = #"{"timeZone":"UTC","items":[\#(event("hol", hour: 8))]}"#

    /// The event Google would answer a write with: the request's body over
    /// a default event, a new ETag, a pending Meet link when one was asked.
    static func echo(_ request: URLRequest, id: String) -> String {
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        var event: [String: Any] = [
            "id": id, "etag": "\"etag-written\"", "status": "confirmed",
            "organizer": ["email": account, "self": true] as [String: Any],
            "start": ["dateTime": time(10)], "end": ["dateTime": time(11)],
        ]
        if id == "own" {
            event["attendees"] = [["email": account, "self": true, "organizer": true, "responseStatus": "accepted"],
                                  ["email": "g1@example.com", "responseStatus": "needsAction"]]
        }
        for (key, value) in body where !(value is NSNull) { event[key] = value }
        if body["conferenceData"] != nil {
            event["conferenceData"] = ["createRequest": ["status": ["statusCode": "pending"]]]
        }
        let data = (try? JSONSerialization.data(withJSONObject: event)) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

/// How many times the stub was asked for one event again.
private final class MeetReads: @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0

    func next() -> Int { lock.withLock { reads += 1; return reads } }
    var count: Int { lock.withLock { reads } }
}

/// What the stub answers writes with; the closures read it.
private final class EditReplies: @unchecked Sendable {
    private let lock = NSLock()
    private var _writeStatus = 200
    private var _attendeesETag = "\"etag-own\""
    private var _rejectMeet = false
    private var _timeout = false

    /// A create asking for a Meet link gets 400.
    var rejectMeet: Bool {
        get { lock.withLock { _rejectMeet } }
        set { lock.withLock { _rejectMeet = newValue } }
    }

    /// Every write times out (it may or may not have reached Google).
    var timeout: Bool {
        get { lock.withLock { _timeout } }
        set { lock.withLock { _timeout = newValue } }
    }

    var writeStatus: Int {
        get { lock.withLock { _writeStatus } }
        set { lock.withLock { _writeStatus = newValue } }
    }

    var attendeesETag: String {
        get { lock.withLock { _attendeesETag } }
        set { lock.withLock { _attendeesETag = newValue } }
    }
}

/// The side panel's writes (PR 3 of the plan): request bodies for create
/// (with and without guests and Meet), edits, guest-list merges, move and
/// delete; `sendUpdates` per choice; `If-Match` and 412; the permission
/// table (read-only calendars, guests, recurring, offline); the guest
/// prompt; the v81 migration. Hostless: stub transport, Keychain and
/// consent; nothing reaches Google.
@MainActor
final class CalendarPanelEditTests: XCTestCase {
    private let account = EditFixture.account
    private let utc = TimeZone(identifier: "UTC")!
    private var window: DateInterval {
        DateInterval(start: EditFixture.start.addingTimeInterval(-7 * 86_400),
                     end: EditFixture.start.addingTimeInterval(31 * 86_400))
    }

    private struct Harness {
        let integration: CalendarIntegration
        let db: DatabaseQueue
        let net: CalendarStubTransport
        let replies: EditReplies
    }

    private func harness(scopes: [String] = CalendarScope.recommended,
                         now: @escaping @MainActor () -> Date = { Date() }) async throws -> Harness {
        let db = try DatabaseQueue()
        try AppDatabase.migrator.migrate(db)
        let account = self.account
        try await db.write { db in
            try Account(id: account, displayName: account, historyId: nil, lastSyncAt: nil,
                        senderName: "").insert(db)
            try CalendarStore.saveGrant(db, accountId: account, scopes: scopes.joined(separator: " "),
                                        at: Date())
        }
        let net = CalendarStubTransport()
        let replies = EditReplies()
        net.respond = { request, _ in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if path.hasSuffix("/users/me/calendarList") { return (200, EditFixture.calendarList, [:]) }
            if path.hasSuffix("/colors") { return (200, EditFixture.colors, [:]) }
            if method == "GET", path.hasSuffix("/events") {
                if path.contains("/calendars/a@example.com/") { return (200, EditFixture.primaryEvents, [:]) }
                if path.contains("/calendars/holidays@example.com/") { return (200, EditFixture.holidayEvents, [:]) }
                return (200, #"{"timeZone":"UTC","items":[]}"#, [:])
            }
            if method == "GET" {
                return (200, #"{"etag":"\#(replies.attendeesETag.replacingOccurrences(of: "\"", with: "\\\""))","attendees":["#
                    + #"\#(EditFixture.selfGuest),{"email":"g1@example.com","responseStatus":"accepted"},"#
                    + #"{"email":"room@example.com","resource":true,"responseStatus":"accepted"}]}"#, [:])
            }
            if replies.rejectMeet, method == "POST", (request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? "")
                .contains("conferenceData") {
                return (400, #"{"error":{"errors":[{"reason":"invalid"}]}}"#, [:])
            }
            guard replies.writeStatus == 200 else {
                return (replies.writeStatus, #"{"error":{"errors":[{"reason":"conditionNotMet"}]}}"#, [:])
            }
            let parts = path.components(separatedBy: "/")
            switch method {
            case "DELETE":
                return (204, "", [:])
            case "POST" where path.hasSuffix("/move"):
                return (200, EditFixture.echo(request, id: parts[parts.count - 2]), [:])
            case "POST":
                return (200, EditFixture.echo(request, id: "created"), [:])
            default:
                return (200, EditFixture.echo(request, id: parts.last ?? ""), [:])
            }
        }
        let keychain = CalendarStubKeychain()
        let deps = CalendarIntegration.Dependencies(
            enabled: true, database: { db }, steps: CalendarStubSteps().steps,
            transport: CalendarTransport { request in
                if replies.timeout, request.httpMethod != "GET",
                   !(request.url?.path.hasSuffix("/freeBusy") ?? false) {
                    _ = try await net.transport.data(request)
                    throw URLError(.timedOut)
                }
                return try await net.transport.data(request)
            },
            readRefreshToken: keychain.reader,
            refresh: { _ in ("access-not-real", 3600) },
            deleteRefreshToken: { _ in errSecSuccess })
        let h = Harness(integration: CalendarIntegration(dependencies: deps, now: now), db: db, net: net,
                        replies: replies)
        await h.integration.panelRefresh(accountId: account, window: window, zone: utc)
        return h
    }

    private func record(_ h: Harness, _ id: String,
                        calendar: String = EditFixture.account) throws -> CalendarPanelEventRecord? {
        try h.db.read {
            try CalendarPanelEventRecord.fetchOne(
                $0, key: ["accountId": self.account, "calendarId": calendar, "eventId": id])
        }
    }

    private func cached(_ h: Harness, _ id: String) throws -> CalendarPanelEventRecord {
        try XCTUnwrap(try record(h, id), "\(id) is cached")
    }

    private func writes(_ h: Harness) -> [URLRequest] {
        h.net.requests.filter { $0.httpMethod != "GET" && !($0.url?.path.hasSuffix("/freeBusy") ?? false) }
    }

    private func body(_ request: URLRequest?) -> [String: Any] {
        request?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
    }

    private func query(_ request: URLRequest?) -> [String: String] {
        guard let url = request?.url,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return [:] }
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    private func at(_ hour: Int) -> Date { EditFixture.start.addingTimeInterval(TimeInterval(hour) * 3_600) }

    private func draft(_ calendarId: String = EditFixture.account, from: Int = 14, to: Int = 15) -> CalendarEventDraft {
        CalendarEventDraft(accountId: account, calendarId: calendarId, start: at(from), end: at(to),
                           timeZone: "Europe/Rome")
    }

    private func create(_ h: Harness, _ d: CalendarEventDraft, send: CalendarClient.SendUpdates = .all,
                        offline: Bool = false) async -> CalendarPanelWriteResult {
        await h.integration.panelCreate(d, sendUpdates: send, offline: offline, window: window, zone: utc)
    }

    private func update(_ h: Harness, _ r: CalendarPanelEventRecord, _ d: CalendarEventDraft,
                        send: CalendarClient.SendUpdates = .all, offline: Bool = false) async -> CalendarPanelWriteResult {
        await h.integration.panelUpdate(r, to: d, sendUpdates: send, offline: offline, window: window, zone: utc)
    }

    private func delete(_ h: Harness, _ r: CalendarPanelEventRecord, send: CalendarClient.SendUpdates = .all,
                        offline: Bool = false) async -> CalendarPanelWriteResult {
        await h.integration.panelDelete(r, sendUpdates: send, offline: offline, window: window, zone: utc)
    }

    // MARK: - Create

    func testCreateWithoutGuestsTellsNobodyAndCachesTheEvent() async throws {
        let h = try await harness()
        var d = draft()
        d.title = "Plan the week"
        let result = await create(h, d, send: .all)
        XCTAssertEqual(result, CalendarPanelWriteResult(saved: true, message: nil))
        let request = try XCTUnwrap(writes(h).last)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertTrue(request.url?.path.hasSuffix("/calendars/a@example.com/events") ?? false)
        XCTAssertEqual(query(request)["sendUpdates"], "none", "no guest: nobody to tell")
        XCTAssertNil(query(request)["conferenceDataVersion"])
        XCTAssertEqual(query(request)["fields"], CalendarClient.eventFields)
        let b = body(request)
        XCTAssertEqual(b["summary"] as? String, "Plan the week")
        XCTAssertEqual((b["start"] as? [String: Any])?["dateTime"] as? String, "2026-12-01T14:00:00Z")
        XCTAssertEqual((b["start"] as? [String: Any])?["timeZone"] as? String, "Europe/Rome")
        XCTAssertEqual((b["end"] as? [String: Any])?["dateTime"] as? String, "2026-12-01T15:00:00Z")
        XCTAssertNil(b["attendees"])
        XCTAssertNil(b["conferenceData"])
        XCTAssertNil(b["description"], "empty fields are not sent")
        XCTAssertEqual(b["id"] as? String, d.newEventId, "a client-made id: a retry cannot duplicate")
        XCTAssertTrue(d.newEventId.allSatisfy { ("a"..."v").contains($0) || ("0"..."9").contains($0) },
                      "Google's base32hex")
        XCTAssertEqual(try cached(h, d.newEventId).title, "Plan the week", "in the cache without a re-read")
        XCTAssertEqual(try cached(h, d.newEventId).etag, "\"etag-written\"")
    }

    func testCreateWithGuestsAndMeet() async throws {
        let h = try await harness()
        var d = draft()
        d.title = "Kick-off"
        d.guests = ["g@example.com"]
        d.addMeet = true
        d.details = "Agenda <b>1</b> & more"
        let result = await create(h, d, send: .all)
        XCTAssertTrue(result.saved)
        let request = writes(h).last
        XCTAssertEqual(query(request)["sendUpdates"], "all")
        XCTAssertEqual(query(request)["conferenceDataVersion"], "1")
        let b = body(request)
        XCTAssertEqual((b["attendees"] as? [[String: Any]])?.compactMap { $0["email"] as? String }, ["g@example.com"])
        let meet = (b["conferenceData"] as? [String: Any])?["createRequest"] as? [String: Any]
        XCTAssertEqual((meet?["conferenceSolutionKey"] as? [String: Any])?["type"] as? String, "hangoutsMeet")
        XCTAssertFalse((meet?["requestId"] as? String ?? "").isEmpty)
        XCTAssertEqual(b["description"] as? String, "Agenda &lt;b&gt;1&lt;/b&gt; &amp; more",
                       "Calendar reads descriptions as HTML: typed text stays text")
        XCTAssertEqual(try cached(h, d.newEventId).conferenceStatus, "pending", "the popover says Meet link pending")

        // "Don't send".
        _ = await create(h, d, send: .none)
        XCTAssertEqual(query(writes(h).last)["sendUpdates"], "none")
    }

    /// Google makes a Meet link after the insert ("pending"): the panel
    /// reads the event again until Google has it, and the link is shown
    /// without waiting for the next refresh.
    func testAPendingMeetLinkIsReadAgainUntilGoogleHasIt() async throws {
        let h = try await harness()
        h.integration.meetFollowUpDelays = [0, 0, 0]
        let reads = MeetReads()
        let base = h.net.respond
        h.net.respond = { request, index in
            let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first { $0.name == "fields" }?.value ?? ""
            guard request.httpMethod == "GET", query.contains("hangoutLink"),
                  let id = request.url?.lastPathComponent, id != "events" else { return base(request, index) }
            let ready = reads.next() > 1
            let conference = ready
                ? #""hangoutLink":"https://meet.google.com/abc-defg-hij","conferenceData":{"entryPoints":[{"entryPointType":"video","uri":"https://meet.google.com/abc-defg-hij"}]}"#
                : #""conferenceData":{"createRequest":{"status":{"statusCode":"pending"}}}"#
            return (200, #"{"id":"\#(id)","etag":"\"etag-meet\"","status":"confirmed","summary":"Kick-off","#
                + #""organizer":{"email":"a@example.com","self":true},"#
                + #""start":{"dateTime":"\#(EditFixture.time(14))"},"end":{"dateTime":"\#(EditFixture.time(15))"},"#
                + conference + "}", [:])
        }
        var d = draft()
        d.title = "Kick-off"
        d.addMeet = true
        let result = await create(h, d)
        XCTAssertTrue(result.saved)
        XCTAssertNil(result.message)
        XCTAssertEqual(try cached(h, d.newEventId).conferenceStatus, "pending", "Google's first answer")
        var linked: String?
        for _ in 0..<200 where linked == nil {
            try await Task.sleep(for: .milliseconds(10))
            linked = try record(h, d.newEventId)?.hangoutLink
        }
        XCTAssertEqual(linked, "https://meet.google.com/abc-defg-hij", "read again until the link is there")
        XCTAssertNil(try cached(h, d.newEventId).conferenceStatus)
        XCTAssertEqual(reads.count, 2, "no read once Google has the link")
    }

    /// A write of the panel's after the pending one wins over the re-read.
    func testAMeetReReadNeverOverwritesALaterWrite() async throws {
        let h = try await harness()
        // Long enough for the rename to be cached before the re-read lands.
        h.integration.meetFollowUpDelays = [0.3]
        let reads = MeetReads()
        let base = h.net.respond
        var d = draft()
        d.addMeet = true
        let id = d.newEventId
        _ = await create(h, d)
        let first = try cached(h, id)
        var renamed = CalendarEventDraft(first, zone: utc)
        renamed.title = "Renamed"
        // The rename's own answer has a new ETag: the re-read is older.
        h.net.respond = { request, index in
            if request.httpMethod == "PATCH" {
                return (200, #"{"id":"\#(id)","etag":"\"etag-new\"","status":"confirmed","summary":"Renamed","#
                    + #""organizer":{"email":"a@example.com","self":true},"#
                    + #""start":{"dateTime":"\#(EditFixture.time(14))"},"end":{"dateTime":"\#(EditFixture.time(15))"}}"#,
                    [:])
            }
            let query = request.url?.query ?? ""
            if request.httpMethod == "GET", query.contains("hangoutLink"), request.url?.lastPathComponent != "events" {
                _ = reads.next()
                return (200, #"{"id":"\#(id)","etag":"\"etag-meet\"","status":"confirmed","summary":"Stale","#
                    + #""start":{"dateTime":"\#(EditFixture.time(14))"},"end":{"dateTime":"\#(EditFixture.time(15))"}}"#,
                    [:])
            }
            return base(request, index)
        }
        _ = await update(h, first, renamed)
        XCTAssertEqual(try cached(h, id).etag, "\"etag-new\"", "the rename is cached before the re-read")
        XCTAssertEqual(reads.count, 0)
        for _ in 0..<200 where reads.count == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(reads.count, 1, "the link was read again once")
        XCTAssertEqual(try cached(h, id).title, "Renamed", "the later write stays")
    }

    func testARetriedCreateIsNeverADuplicate() async throws {
        let h = try await harness()
        h.replies.timeout = true
        var d = draft()
        d.title = "Maybe sent"
        let lost = await create(h, d)
        XCTAssertEqual(lost, .refused(CalendarIntegration.unconfirmedMessage),
                       "it may have reached Google: never \"nothing was changed\"")
        h.replies.timeout = false
        h.replies.writeStatus = 409
        let retried = await create(h, d)
        XCTAssertTrue(retried.saved, "Google has the id already: saved")
        XCTAssertEqual(Set(writes(h).compactMap { body($0)["id"] as? String }), [d.newEventId], "the same id twice")
    }

    func testServerErrorIsUnconfirmedAndReadsAgain() async throws {
        let h = try await harness()
        h.replies.writeStatus = 503
        let lists = h.net.requests.filter { $0.url?.path.hasSuffix("/events") ?? false }.count
        let solo = try cached(h, "solo")
        var d = CalendarEventDraft(solo, zone: utc)
        d.title = "Maybe"
        let result = await update(h, solo, d)
        XCTAssertEqual(result, .refused(CalendarIntegration.unconfirmedMessage))
        XCTAssertGreaterThan(h.net.requests.filter { $0.url?.path.hasSuffix("/events") ?? false }.count, lists)
    }

    func testRefusedMeetCreatesTheEventWithoutIt() async throws {
        let h = try await harness()
        h.replies.rejectMeet = true
        var d = draft()
        d.addMeet = true
        let result = await create(h, d)
        XCTAssertEqual(result, CalendarPanelWriteResult(saved: true, message: CalendarIntegration.meetFailedMessage))
        XCTAssertEqual(writes(h).count, 2)
        XCTAssertNil(body(writes(h).last)["conferenceData"])
        XCTAssertNil(query(writes(h).last)["conferenceDataVersion"])
    }

    func testAllDayLengthIsKeptInDaysAcrossDST() {
        var rome = Calendar(identifier: .gregorian)
        rome.timeZone = TimeZone(identifier: "Europe/Rome")!
        func midnight(_ m: Int, _ d: Int) -> Date { rome.date(from: DateComponents(year: 2026, month: m, day: d))! }
        // Two days over 25 October (25 hours) and over 29 March (23 hours).
        for (from, to) in [((10, 24), (10, 26)), ((3, 28), (3, 30))] {
            var d = draft(from: 0, to: 1)
            d.isAllDay = true
            d.start = midnight(10, 1)
            d.end = midnight(10, 3)
            let moved = d.movingStart(to: midnight(from.0, from.1), calendar: rome)
            XCTAssertEqual(moved.start, midnight(from.0, from.1))
            XCTAssertEqual(moved.end, midnight(to.0, to.1), "two days, not 48 hours")
        }
        var timed = draft(from: 9, to: 10)
        timed = timed.movingStart(to: at(12), calendar: rome)
        XCTAssertEqual(timed.end, at(13))
    }

    func testAllDayCreateSendsDatesWithAnExclusiveEnd() async throws {
        let h = try await harness()
        var d = draft(from: 0, to: 48)
        d.isAllDay = true
        _ = await create(h, d)
        let b = body(writes(h).last)
        XCTAssertEqual(b["start"] as? [String: String], ["date": "2026-12-01"])
        XCTAssertEqual(b["end"] as? [String: String], ["date": "2026-12-03"])
    }

    func testCreateOnAReadOnlyCalendarIsRefusedBeforeAnyRequest() async throws {
        let h = try await harness()
        let result = await create(h, draft("holidays@example.com"))
        XCTAssertEqual(result, .refused(CalendarPanelPermissions.readOnlyNote))
        XCTAssertTrue(writes(h).isEmpty)
    }

    func testBadDraftsAreRefused() async throws {
        let h = try await harness()
        var d = draft(from: 15, to: 14)
        let r1 = await create(h, d).message
        XCTAssertEqual(r1, "The event must end after it starts.")
        d = draft()
        d.guests = ["not an address"]
        let r2 = await create(h, d).saved
        XCTAssertFalse(r2)
        XCTAssertTrue(writes(h).isEmpty)
    }

    // MARK: - Edit

    func testEditSendsOnlyWhatChangedUnderTheETag() async throws {
        let h = try await harness()
        let solo = try cached(h, "solo")
        XCTAssertEqual(solo.etag, "\"etag-solo\"")
        XCTAssertEqual(solo.timeZone, "Europe/Rome")
        var d = CalendarEventDraft(solo, zone: utc)
        d.title = "Renamed"
        d.location = "Room 1"
        d.start = at(11)
        d.end = at(12)
        let result = await update(h, solo, d, send: .all)
        XCTAssertTrue(result.saved)
        let request = try XCTUnwrap(writes(h).last)
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertTrue(request.url?.path.hasSuffix("/calendars/a@example.com/events/solo") ?? false)
        XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"etag-solo\"")
        XCTAssertEqual(query(request)["sendUpdates"], "none", "no guests: nobody to tell")
        let b = body(request)
        XCTAssertEqual(Set(b.keys), ["summary", "location", "start", "end"])
        XCTAssertEqual((b["start"] as? [String: Any])?["timeZone"] as? String, "Europe/Rome",
                       "the event keeps its own zone")
        XCTAssertEqual(try cached(h, "solo").title, "Renamed")
        XCTAssertEqual(try cached(h, "solo").etag, "\"etag-written\"")
    }

    func testEditWithGuestsUsesTheUsersChoice() async throws {
        let h = try await harness()
        let own = try cached(h, "own")
        var d = CalendarEventDraft(own, zone: utc)
        XCTAssertEqual(d.guests, ["g1@example.com"], "the user's own entry and rooms are not guests to edit")
        d.title = "Moved agenda"
        _ = await update(h, own, d, send: .all)
        XCTAssertEqual(query(writes(h).last)["sendUpdates"], "all")
        let again = try cached(h, "own")
        var d2 = CalendarEventDraft(again, zone: utc)
        d2.title = "Moved again"
        _ = await update(h, again, d2, send: .none)
        XCTAssertEqual(writes(h).count, 2)
        XCTAssertEqual(query(writes(h).last)["sendUpdates"], "none")
    }

    func testColourChangeTellsNobody() async throws {
        let h = try await harness()
        let own = try cached(h, "own")
        var d = CalendarEventDraft(own, zone: utc)
        d.colorId = "11"
        _ = await update(h, own, d, send: .all)
        XCTAssertEqual(query(writes(h).last)["sendUpdates"], "none")
        XCTAssertEqual(body(writes(h).last) as? [String: String], ["colorId": "11"])
        XCTAssertEqual(try cached(h, "own").colorHex, "#d50000", "the event palette's colour")

        // Back to the calendar's colour: cleared, not left as it was.
        let coloured = try cached(h, "own")
        d = CalendarEventDraft(coloured, zone: utc)
        d.colorId = nil
        _ = await update(h, coloured, d)
        XCTAssertTrue(body(writes(h).last)["colorId"] is NSNull)
    }

    func testGuestEditIsMergedIntoGooglesOwnList() async throws {
        let h = try await harness()
        let own = try cached(h, "own")
        var d = CalendarEventDraft(own, zone: utc)
        d.guests = ["new@example.com"]
        let result = await update(h, own, d, send: .all)
        XCTAssertTrue(result.saved)
        let read = h.net.requests.last { $0.httpMethod == "GET" && ($0.url?.path.hasSuffix("/events/own") ?? false) }
        XCTAssertEqual(query(read)["fields"], "attendees,etag")
        let attendees = (body(writes(h).last)["attendees"] as? [[String: Any]]) ?? []
        let emails = attendees.compactMap { $0["email"] as? String }
        XCTAssertEqual(Set(emails), ["a@example.com", "room@example.com", "new@example.com"],
                       "removed g1, added new; the user and the room kept")
        XCTAssertEqual(attendees.first { $0["email"] as? String == "room@example.com" }?["resource"] as? Bool, true,
                       "Google's entries are sent back whole")
        XCTAssertEqual(query(writes(h).last)["sendUpdates"], "all")
    }

    func testGuestEditOnAnEventChangedSinceItWasReadIsRefused() async throws {
        let h = try await harness()
        h.replies.attendeesETag = "\"etag-newer\""
        let own = try cached(h, "own")
        var d = CalendarEventDraft(own, zone: utc)
        d.guests = ["new@example.com"]
        let result = await update(h, own, d)
        XCTAssertEqual(result, .refused(CalendarIntegration.changedElsewhereMessage))
        XCTAssertTrue(writes(h).isEmpty, "nothing merged into a newer list")
    }

    func testPreconditionFailedRefreshesAndNeverOverwrites() async throws {
        let h = try await harness()
        h.replies.writeStatus = 412
        let solo = try cached(h, "solo")
        var d = CalendarEventDraft(solo, zone: utc)
        d.title = "Mine"
        let listsBefore = h.net.requests.filter { $0.url?.path.hasSuffix("/events") ?? false }.count
        let result = await update(h, solo, d)
        XCTAssertEqual(result, .refused(CalendarIntegration.changedElsewhereMessage))
        XCTAssertEqual(writes(h).count, 1, "one try, no second write without If-Match")
        XCTAssertGreaterThan(h.net.requests.filter { $0.url?.path.hasSuffix("/events") ?? false }.count, listsBefore,
                             "the account is read again")
        XCTAssertEqual(try cached(h, "solo").title, "Event solo", "Google's version, not the user's")

        // Delete too.
        let deleted = await delete(h, try cached(h, "solo"))
        XCTAssertEqual(deleted, .refused(CalendarIntegration.changedElsewhereMessage))
        XCTAssertNotNil(try record(h, "solo"))
    }

    func testMoveUsesEventsMoveUnderTheETag() async throws {
        let h = try await harness()
        let solo = try cached(h, "solo")
        var d = CalendarEventDraft(solo, zone: utc)
        d.calendarId = "work@example.com"
        let result = await update(h, solo, d)
        XCTAssertTrue(result.saved)
        XCTAssertEqual(writes(h).count, 1, "nothing else changed: no patch")
        let request = try XCTUnwrap(writes(h).last)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertTrue(request.url?.path.hasSuffix("/calendars/a@example.com/events/solo/move") ?? false)
        XCTAssertEqual(query(request)["destination"], "work@example.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"etag-solo\"")
        XCTAssertNil(try record(h, "solo"))
        XCTAssertNotNil(try record(h, "solo", calendar: "work@example.com"))

        // A change and a move: the patch first, the move under its new ETag.
        let moved = try XCTUnwrap(try record(h, "solo", calendar: "work@example.com"))
        var back = CalendarEventDraft(moved, zone: utc)
        back.calendarId = account
        back.title = "Back home"
        _ = await update(h, moved, back)
        let last = writes(h).suffix(2)
        XCTAssertEqual(last.map(\.httpMethod), ["PATCH", "POST"])
        XCTAssertEqual(last.last?.value(forHTTPHeaderField: "If-Match"), "\"etag-written\"")
    }

    /// A single event made a series from its "Repeat" menu (DEC-129):
    /// the rule alone, in its zone's weekday, under the ETag.
    func testASingleEventTakesARule() async throws {
        let h = try await harness()
        let solo = try cached(h, "solo")
        var d = CalendarEventDraft(solo, zone: utc)
        d.repeats = .weekly
        d.repeatEdited = true
        let result = await update(h, solo, d, send: .none)
        XCTAssertTrue(result.saved)
        let patch = try XCTUnwrap(writes(h).last)
        XCTAssertEqual(patch.httpMethod, "PATCH")
        XCTAssertTrue(patch.url?.path.hasSuffix("/events/solo") ?? false)
        XCTAssertEqual(patch.value(forHTTPHeaderField: "If-Match"), "\"etag-solo\"")
        let b = body(patch)
        XCTAssertEqual(b["recurrence"] as? [String], ["RRULE:FREQ=WEEKLY;BYDAY=TU"], "Tuesday 1 December, 11:00 in Rome")
        // Google needs a series' zone on its start: the same times, with it.
        let start = try XCTUnwrap(b["start"] as? [String: Any])
        XCTAssertEqual(start["dateTime"] as? String, "2026-12-01T10:00:00Z")
        XCTAssertEqual(start["timeZone"] as? String, "Europe/Rome")
        XCTAssertEqual((b["end"] as? [String: Any])?["timeZone"] as? String, "Europe/Rome")
        XCTAssertEqual(Set(b.keys), ["recurrence", "start", "end"], "nothing else")
    }

    func testFormattedTextIsNeverSentBackPlain() async throws {
        let h = try await harness()
        let rich = try cached(h, "rich")
        XCTAssertTrue(rich.detailsLossy, "HTML removed in the cache")
        XCTAssertFalse(rich.titleLossy || rich.locationLossy)
        var d = CalendarEventDraft(rich, zone: utc)
        d.details = "Agenda: bold, edited"
        let refused = await update(h, rich, d)
        XCTAssertEqual(refused, .refused(CalendarIntegration.lossyRemindersMessage))
        XCTAssertTrue(writes(h).isEmpty)
        d = CalendarEventDraft(rich, zone: utc)
        d.location = "Room 2"
        let saved = await update(h, rich, d)
        XCTAssertTrue(saved.saved, "the other fields still change")
        XCTAssertEqual(Set(body(writes(h).last).keys), ["location"], "the description is not sent")
    }

    func testOwnEscapedDescriptionStaysEditable() throws {
        let owner = CalendarPanelCalendarRecord(
            accountId: account, calendarId: account, name: "Me", colorHex: "#039be5", textHex: nil,
            accessRole: "owner", timeZone: nil, isPrimary: true, googleSelected: true, userShown: nil,
            position: 0, refreshedAt: nil)
        var event = GCalendarEvent(id: "e", start: GEventDateTime(dateTime: EditFixture.time(9)),
                                   end: GEventDateTime(dateTime: EditFixture.time(10)))
        func cachedDetails(_ description: String) throws -> CalendarPanelEventRecord {
            let json = #"{"id":"e","description":"\#(description)","start":{"dateTime":"\#(EditFixture.time(9))"},"#
                + #""end":{"dateTime":"\#(EditFixture.time(10))"}}"#
            event = try JSONDecoder().decode(GCalendarEvent.self, from: Data(json.utf8))
            return try XCTUnwrap(CalendarPanelStore.record(event, accountId: account, calendar: owner,
                                                           calendarTimeZone: "UTC", fallback: utc, palette: nil))
        }
        XCTAssertFalse(try cachedDetails("Tom &amp; Jerry &lt;3").detailsLossy, "what DreaMail itself wrote")
        XCTAssertTrue(try cachedDetails("<b>Tom</b>").detailsLossy)
    }

    func testAllDayDaysKeepTheirDateAcrossZones() {
        let rome = TimeZone(identifier: "Europe/Rome")!
        let newYork = TimeZone(identifier: "America/New_York")!
        // 1–2 December in Rome: midnight there is 18:00 the day before in New York.
        let start = CalendarSpan.localMidnight("2026-12-01", in: rome)!
        let end = CalendarSpan.localMidnight("2026-12-03", in: rome)!
        XCTAssertEqual(CalendarEventDraft.sameDay(start, from: rome, to: newYork),
                       CalendarSpan.localMidnight("2026-12-01", in: newYork))
        XCTAssertEqual(CalendarEventBody.day(CalendarEventDraft.sameDay(end, from: rome, to: newYork), in: newYork),
                       "2026-12-03", "the patch writes the same dates")
    }

    func testZeroLengthEventsCanBeChanged() {
        XCTAssertNil(CalendarEventBody.problem(draft(from: 9, to: 9)))
    }

    // MARK: - Delete

    func testDeleteSendsTheETagAndTheChoice() async throws {
        let h = try await harness()
        let result = await delete(h, try cached(h, "own"), send: .all)
        XCTAssertTrue(result.saved)
        let request = try XCTUnwrap(writes(h).last)
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"etag-own\"")
        XCTAssertEqual(query(request)["sendUpdates"], "all")
        XCTAssertNil(try record(h, "own"))

        _ = await delete(h, try cached(h, "solo"), send: .all)
        XCTAssertEqual(query(writes(h).last)["sendUpdates"], "none", "no guests: nobody to tell")
    }

    func testAGuestsDeleteNeverNotifies() async throws {
        let h = try await harness()
        let result = await delete(h, try cached(h, "invited"), send: .all)
        XCTAssertTrue(result.saved)
        XCTAssertEqual(query(writes(h).last)["sendUpdates"], "none")
    }

    func testDeletingAnEventAlreadyGoneIsDone() async throws {
        let h = try await harness()
        h.replies.writeStatus = 404
        let result = await delete(h, try cached(h, "solo"))
        XCTAssertTrue(result.saved)
        XCTAssertNil(try record(h, "solo"))
    }

    // MARK: - Permission table

    func testReadOnlyCalendarRefusesEveryWrite() async throws {
        let h = try await harness()
        let hol = try XCTUnwrap(try record(h, "hol", calendar: "holidays@example.com"))
        var d = CalendarEventDraft(hol, zone: utc)
        d.title = "Mine now"
        let r3 = await update(h, hol, d)
        XCTAssertEqual(r3, .refused(CalendarPanelPermissions.readOnlyNote))
        let r4 = await delete(h, hol)
        XCTAssertEqual(r4, .refused(CalendarPanelPermissions.readOnlyNote))
        XCTAssertTrue(writes(h).isEmpty)
    }

    func testGuestLimits() async throws {
        let h = try await harness()
        let invited = try cached(h, "invited")
        var d = CalendarEventDraft(invited, zone: utc)
        d.title = "Not mine to rename"
        let r5 = await update(h, invited, d)
        XCTAssertEqual(r5, .refused(CalendarPanelPermissions.guestNote))
        d = CalendarEventDraft(invited, zone: utc)
        d.calendarId = "work@example.com"
        let r6 = await update(h, invited, d).saved
        XCTAssertFalse(r6, "only the organizer moves an event")
        XCTAssertTrue(writes(h).isEmpty)
        d = CalendarEventDraft(invited, zone: utc)
        d.colorId = "11"
        let r7 = await update(h, invited, d).saved
        XCTAssertTrue(r7, "the colour is the guest's own")
        XCTAssertEqual(query(writes(h).last)["sendUpdates"], "none")

        // Guests who may modify: as the organizer, short of moving it.
        let modifiable = try cached(h, "modifiable")
        let calendars = await h.integration.panelCalendars(accountIds: [account])
        let p = h.integration.panelPermissions(modifiable, calendars: calendars, offline: false)
        XCTAssertTrue(p.editFields && p.editGuests && p.deleteRemovesOwnCopyOnly)
        XCTAssertFalse(p.move || p.addMeet)
        d = CalendarEventDraft(modifiable, zone: utc)
        d.title = "Shared edit"
        let r8 = await update(h, modifiable, d).saved
        XCTAssertTrue(r8)
    }

    /// PR 4 opened recurring events ("This event" / "All events",
    /// `CalendarPanelRSVPDragTests`); DEC-129 lets the organizer move one
    /// to another calendar, but only with its whole series: "This event"
    /// alone is refused before any request.
    func testARecurringEventMovesOnlyWithItsSeries() async throws {
        let h = try await harness()
        let series = try cached(h, "series")
        let p = h.integration.panelPermissions(series, calendars: await h.integration.panelCalendars(
            accountIds: [account]), offline: false)
        XCTAssertTrue(p.editFields && p.delete)
        XCTAssertTrue(p.move, "the organizer moves the series")
        var d = CalendarEventDraft(series, zone: utc)
        d.calendarId = "work@example.com"
        let r9 = await update(h, series, d)
        XCTAssertEqual(r9, .refused(CalendarEventBody.seriesMoveMessage))
        let following = await h.integration.panelUpdate(series, to: d, scope: .thisAndFollowing, sendUpdates: .all,
                                                        offline: false, window: window, zone: utc)
        XCTAssertEqual(following, .refused(CalendarEventBody.seriesMoveMessage))
        XCTAssertTrue(writes(h).isEmpty)
        // A guest's copy never moves, series or not.
        let invited = try cached(h, "invited")
        let guest = h.integration.panelPermissions(invited, calendars: await h.integration.panelCalendars(
            accountIds: [account]), offline: false)
        XCTAssertFalse(guest.move, "only the organizer moves an event")
    }

    func testNoWriteOffline() async throws {
        let h = try await harness()
        let before = h.net.requests.count
        let solo = try cached(h, "solo")
        var d = CalendarEventDraft(solo, zone: utc)
        d.title = "Offline edit"
        let offline = CalendarPanelWriteResult.refused(CalendarPanelPermissions.offlineNote)
        let r11 = await create(h, draft(), offline: true)
        XCTAssertEqual(r11, offline)
        let r12 = await update(h, solo, d, offline: true)
        XCTAssertEqual(r12, offline)
        let r13 = await delete(h, solo, offline: true)
        XCTAssertEqual(r13, offline)
        XCTAssertEqual(h.net.requests.count, before, "no request at all, and no queue (DEC-110)")
    }

    func testPermissionTable() throws {
        let owner = CalendarPanelCalendarRecord(
            accountId: account, calendarId: account, name: "Me", colorHex: "#039be5", textHex: nil,
            accessRole: "owner", timeZone: nil, isPrimary: true, googleSelected: true, userShown: nil,
            position: 0, refreshedAt: nil)
        var reader = owner
        reader.accessRole = "reader"
        let base = try XCTUnwrap(CalendarPanelStore.record(
            GCalendarEvent(id: "e", start: GEventDateTime(dateTime: EditFixture.time(9)),
                           end: GEventDateTime(dateTime: EditFixture.time(10)),
                           organizer: GEventOrganizer(email: account, isSelf: true)),
            accountId: account, calendar: owner, calendarTimeZone: "UTC", fallback: utc, palette: nil))
        func of(_ event: CalendarPanelEventRecord, _ calendar: CalendarPanelCalendarRecord? = nil,
                canWrite: Bool = true, offline: Bool = false) -> CalendarPanelPermissions {
            CalendarPanelPermissions.of(event, calendar: calendar ?? owner, canWrite: canWrite, offline: offline)
        }
        let full = of(base)
        XCTAssertTrue(full.editFields && full.editGuests && full.addMeet && full.changeColor && full.move && full.delete)
        XCTAssertFalse(full.deleteRemovesOwnCopyOnly)
        XCTAssertNil(full.note)

        XCTAssertEqual(of(base, reader), CalendarPanelPermissions(note: CalendarPanelPermissions.readOnlyNote))
        XCTAssertEqual(of(base, canWrite: false).note, CalendarPanelPermissions.noWriteNote)
        XCTAssertEqual(of(base, offline: true).note, CalendarPanelPermissions.offlineNote)
        var writerNoPrivate = owner
        writerNoPrivate.accessRole = "writerWithoutPrivateAccess"
        XCTAssertTrue(of(base, writerNoPrivate).editFields)

        var locked = base
        locked.locked = true
        XCTAssertEqual(of(locked), CalendarPanelPermissions(changeColor: true, delete: true,
                                                            note: CalendarPanelPermissions.lockedNote))
        var copy = base
        copy.privateCopy = true
        copy.organizerIsSelf = false
        XCTAssertEqual(of(copy), CalendarPanelPermissions(changeColor: true, delete: true,
                                                          deleteRemovesOwnCopyOnly: true,
                                                          note: CalendarPanelPermissions.privateCopyNote))
        var focus = base
        focus.eventType = "focusTime"
        XCTAssertEqual(of(focus), CalendarPanelPermissions(delete: true,
                                                           note: CalendarPanelPermissions.specialTypeDeleteNote))
        var birthday = base
        birthday.eventType = "birthday"
        XCTAssertEqual(of(birthday), CalendarPanelPermissions(note: CalendarPanelPermissions.specialTypeNote))
        var busy = base
        busy.busyOnly = true
        XCTAssertFalse(of(busy).canEdit || of(busy).delete)
    }

    // MARK: - Guest prompt

    func testGuestPromptAsGmail() throws {
        var d = draft()
        XCTAssertNil(CalendarGuestPrompt.forCreate(d), "no guests: no question")
        d.guests = ["g@example.com"]
        XCTAssertEqual(CalendarGuestPrompt.forCreate(d), .invite)
        XCTAssertEqual(CalendarGuestPrompt.invite.title,
                       "Would you like to send invitation emails to Google Calendar guests?")

        var recoloured = d
        recoloured.colorId = "11"
        XCTAssertNil(CalendarGuestPrompt.forUpdate(from: d, to: recoloured), "colour never asks")
        var moved = d
        moved.calendarId = "work@example.com"
        XCTAssertNil(CalendarGuestPrompt.forUpdate(from: d, to: moved), "calendar never asks")
        var retimed = d
        retimed.start = at(16)
        retimed.end = at(17)
        XCTAssertEqual(CalendarGuestPrompt.forUpdate(from: d, to: retimed), .update)
        var alone = draft()
        let renamed: CalendarEventDraft = { var r = alone; r.title = "x"; return r }()
        XCTAssertNil(CalendarGuestPrompt.forUpdate(from: alone, to: renamed))
        alone.guests = []
        var invited = alone
        invited.guests = ["new@example.com"]
        XCTAssertEqual(CalendarGuestPrompt.forUpdate(from: alone, to: invited), .update, "a new guest hears of it")
        XCTAssertTrue(CalendarGuestPrompt.update.title.contains("update emails"))
        XCTAssertTrue(CalendarGuestPrompt.cancel.title.contains("cancellation emails"))
        XCTAssertFalse(CalendarGuestPrompt.removeOwnCopy.asksSend)
        XCTAssertEqual(CalendarGuestPrompt.removeOwnCopy.title,
                       "Remove this event from your calendar? The organizer is not notified.")
    }

    // MARK: - Quick create and drafts

    func testClickAndDragOnTheGrid() {
        let day = DateInterval(start: EditFixture.start, duration: 86_400)
        let hour = CalendarDayLayout.hourHeight
        let click = CalendarPanelNewEvent.span(fromY: 10.7 * hour, toY: 10.7 * hour + 2, day: day)
        XCTAssertEqual(click.start, at(10).addingTimeInterval(1_800), "the half hour clicked")
        XCTAssertEqual(click.duration, 3_600, "an hour (DEC-112)")
        let drag = CalendarPanelNewEvent.span(fromY: 9.2 * hour, toY: 10.3 * hour, day: day)
        XCTAssertEqual(drag.start, at(9))
        XCTAssertEqual(drag.end, at(10).addingTimeInterval(1_800), "15-minute steps")
        let upward = CalendarPanelNewEvent.span(fromY: 10.3 * hour, toY: 9.2 * hour, day: day)
        XCTAssertEqual(upward, drag)
        let late = CalendarPanelNewEvent.span(fromY: 23.9 * hour, toY: 23.9 * hour, day: day)
        XCTAssertEqual(late.end, day.end, "never past midnight")
    }

    func testNewEventsGoToTheOpenConversationsAccount() {
        func calendar(_ account: String, _ id: String, primary: Bool) -> CalendarPanelCalendarRecord {
            CalendarPanelCalendarRecord(accountId: account, calendarId: id, name: id, colorHex: "#039be5",
                                        textHex: nil, accessRole: "owner", timeZone: nil, isPrimary: primary,
                                        googleSelected: true, userShown: nil, position: 0, refreshedAt: nil)
        }
        let writable = [calendar("a@example.com", "work@example.com", primary: false),
                        calendar("a@example.com", "a@example.com", primary: true),
                        calendar("b@example.com", "b@example.com", primary: true)]
        let order = ["a@example.com", "b@example.com"]
        XCTAssertEqual(CalendarPanelNewEvent.defaultCalendar(writable, preferredAccount: "b@example.com",
                                                             accountOrder: order)?.calendarId, "b@example.com")
        XCTAssertEqual(CalendarPanelNewEvent.defaultCalendar(writable, preferredAccount: nil,
                                                             accountOrder: order)?.calendarId, "a@example.com")
        XCTAssertNil(CalendarPanelNewEvent.defaultCalendar([], preferredAccount: nil, accountOrder: order))
    }

    func testGuestAddresses() {
        XCTAssertTrue(CalendarEventBody.isAddress("g@example.com"))
        for bad in ["g", "g@", "@example.com", "g@example", "g @example.com", "g@example.com>", "g@.com"] {
            XCTAssertFalse(CalendarEventBody.isAddress(bad), bad)
        }
    }

    // MARK: - Scope (DEC-112)

    func testWritesNeedOnlyTheGrantedEventsScope() async throws {
        XCTAssertTrue(CalendarScope.recommended.contains(CalendarScope.events))
        XCTAssertTrue(CalendarGrant(scopes: [CalendarScope.events]).canWriteEvents,
                      "calendar.events covers insert, patch, move and delete")
        let h = try await harness(scopes: [CalendarScope.eventsFreeBusy, CalendarScope.calendarListReadOnly])
        let r14 = await create(h, draft())
        XCTAssertEqual(r14, .refused(CalendarPanelPermissions.noWriteNote))
        XCTAssertTrue(writes(h).isEmpty)
    }

    // MARK: - Migration v81

    func testMigrationV81AddsTheEditColumnsAndEmptiesTheCache() throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q, upTo: "v80")
        let account = self.account
        try q.write { db in
            try Account(id: account, displayName: account, historyId: nil, lastSyncAt: nil,
                        senderName: "").insertIntoEarlierSchema(db)
            try CalendarStore.saveGrant(db, accountId: account, scopes: CalendarScope.events, at: Date())
            try db.execute(sql: """
                INSERT INTO calendarPanelCalendar (accountId, calendarId, name, colorHex, refreshedAt)
                VALUES (?, ?, 'Me', '#039be5', ?)
                """, arguments: [account, account, Date()])
            try db.execute(sql: """
                INSERT INTO calendarPanelEvent (accountId, calendarId, eventId, startAt, endAt, isAllDay, title,
                    location, details, organizerIsSelf, attendees, attendeesOmitted, guestsHidden, colorHex,
                    entryPoints, busyOnly)
                VALUES (?, ?, 'e', ?, ?, 0, 'T', '', '', 1, '[]', 0, 0, '#039be5', '[]', 0)
                """, arguments: [account, account, Date(), Date()])
        }
        try AppDatabase.migrator.migrate(q)
        try q.read { db in
            let columns = Set(try db.columns(in: "calendarPanelEvent").map(\.name))
            XCTAssertTrue(columns.isSuperset(of: ["etag", "guestsCanModify", "locked", "privateCopy",
                                                  "conferenceStatus", "timeZone", "titleLossy",
                                                  "locationLossy", "detailsLossy"]))
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM calendarPanelEvent"), 0,
                           "read again with ETags at the next refresh")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM calendarPanelCalendar"), 1)
            XCTAssertNil(try Date.fetchOne(db, sql: "SELECT refreshedAt FROM calendarPanelCalendar"))
        }
    }
}

/// The panel's own writes against its refreshes, and deletes that outlive
/// the panel. The stub's lists never change: they are what a Google list
/// lagging behind a write, or a read begun before it, returns.
extension CalendarPanelEditTests {
    @MainActor private final class Clock {
        var now = Date()
    }

    private func refresh(_ h: Harness) async {
        await h.integration.panelRefresh(accountId: account, window: window, zone: utc)
    }

    private func sendDelete(_ h: Harness, _ r: CalendarPanelEventRecord,
                            offline: Bool = false) -> Task<CalendarPanelWriteResult, Never> {
        h.integration.panelSendDelete(r, sendUpdates: .all, offline: offline, window: window, zone: utc)
    }

    func testARefreshDoesNotUndoTheWritesItDidNotSeeYet() async throws {
        let clock = Clock()
        let h = try await harness(now: { clock.now })
        let own = try cached(h, "own")
        var renamed = CalendarEventDraft(own, zone: utc)
        renamed.title = "Renamed"
        let r1 = await update(h, own, renamed)
        XCTAssertTrue(r1.saved)
        var moved = CalendarEventDraft(try cached(h, "rich"), zone: utc)
        moved.calendarId = "work@example.com"
        let r2 = await update(h, try cached(h, "rich"), moved)
        XCTAssertTrue(r2.saved)
        let r3 = await sendDelete(h, try cached(h, "solo")).value
        XCTAssertTrue(r3.saved)
        let created = draft()
        let r4 = await create(h, created)
        XCTAssertTrue(r4.saved)
        XCTAssertNotNil(try record(h, created.newEventId), "cached under its client-made id")

        await refresh(h)
        XCTAssertEqual(try cached(h, "own").title, "Renamed", "an older version does not roll the edit back")
        XCTAssertNil(try record(h, "rich"), "the move's source does not get it back")
        XCTAssertNotNil(try record(h, "rich", calendar: "work@example.com"), "nor does its destination lose it")
        XCTAssertNil(try record(h, "solo"), "a delete is not undone")
        XCTAssertNotNil(try record(h, created.newEventId), "a new event is not removed")
        XCTAssertNotNil(try record(h, "invited"), "the rest is Google's list")

        // Bounded: past the protection Google's list is the truth again.
        clock.now = clock.now.addingTimeInterval(CalendarIntegration.localWriteLifetime + 1)
        await refresh(h)
        XCTAssertEqual(try cached(h, "own").title, "Event own")
        XCTAssertNotNil(try record(h, "rich"))
        XCTAssertNil(try record(h, "rich", calendar: "work@example.com"))
        XCTAssertNotNil(try record(h, "solo"))
        XCTAssertNil(try record(h, created.newEventId))
    }

    func testOnlyAnOlderReadGivesWayToTheLocalWrite() async throws {
        let h = try await harness()
        let read = try cached(h, "solo")
        var mine = read
        mine.title = "Mine"
        mine.etag = "\"etag-mine\""
        let key = CalendarPanelLocalWrite.Key(accountId: account, calendarId: account, eventId: "solo")
        let put = CalendarPanelLocalWrite(key: key, change: .put(mine, older: [read.etag ?? ""]), at: Date())
        XCTAssertEqual(CalendarPanelStore.merged([read], keeping: [put]).map(\.title), ["Mine"], "older: kept")
        var newer = read
        newer.etag = "\"etag-later\""
        newer.title = "Changed on the web"
        XCTAssertEqual(CalendarPanelStore.merged([newer], keeping: [put]).map(\.title), ["Changed on the web"],
                       "Google changed it since: Google's")
        XCTAssertEqual(CalendarPanelStore.merged([], keeping: [put]).map(\.title), ["Mine"], "not listed yet: kept")
        let gone = CalendarPanelLocalWrite(key: key, change: .gone, at: Date())
        XCTAssertTrue(CalendarPanelStore.merged([read], keeping: [gone]).isEmpty)

        // An instance dragged, then its series deleted: neither comes back.
        var instance = mine
        instance.eventId = "s_1"
        instance.recurringEventId = "s"
        let dragged = CalendarPanelLocalWrite(
            key: .init(accountId: account, calendarId: account, eventId: "s_1"),
            change: .put(instance, older: []), at: Date())
        let series = CalendarPanelLocalWrite(
            key: .init(accountId: account, calendarId: account, eventId: "s", series: true),
            change: .seriesGone, at: Date())
        var listed = read
        listed.eventId = "s_2"
        listed.recurringEventId = "s"
        XCTAssertTrue(CalendarPanelStore.merged([listed], keeping: [dragged, series]).isEmpty)

        // A write moved out of the window counts as gone from it.
        var later = mine
        later.startAt = window.end.addingTimeInterval(86_400)
        later.endAt = later.startAt.addingTimeInterval(3_600)
        let outside = CalendarPanelLocalWrite(key: key, change: .put(later, older: []), at: Date()).within(window)
        XCTAssertTrue(CalendarPanelStore.merged([read], keeping: [outside]).isEmpty)
    }

    func testLocalWritesAreBoundedAndForgottenOnDisconnect() async throws {
        let h = try await harness()
        let record = try cached(h, "solo")
        for i in 0...(CalendarIntegration.localWriteLimit + 10) {
            h.integration.noteLocalWrite(.init(accountId: account, calendarId: account, eventId: "e\(i)"),
                                         .put(record, older: []))
        }
        XCTAssertEqual(h.integration.panelLocalWrites.count, CalendarIntegration.localWriteLimit)
        await h.integration.forget(accountId: account)
        XCTAssertTrue(h.integration.panelLocalWrites.isEmpty)
    }

    func testADeleteGoesWithoutThePanelAndStaysHiddenUntilItEnds() async throws {
        let h = try await harness()
        let solo = try cached(h, "solo")
        // What the panel does when it closes during the notice: hand the
        // delete over and go away. Nothing waits on the task.
        let task = sendDelete(h, solo)
        XCTAssertTrue(h.integration.panelHides(solo), "hidden while Google has not answered")
        XCTAssertEqual(h.integration.panelDeleting.count, 1)
        let result = await task.value
        XCTAssertTrue(result.saved)
        XCTAssertEqual(writes(h).last?.httpMethod, "DELETE")
        XCTAssertNil(try record(h, "solo"))
        XCTAssertTrue(h.integration.panelDeleting.isEmpty)
        XCTAssertTrue(h.integration.panelHides(solo), "still hidden: no flash before the panel reads its cache")
        XCTAssertNil(h.integration.panelNotice)
    }

    func testTheUndoNoticeHidesUntilSentOrUndone() async throws {
        let h = try await harness()
        let solo = try cached(h, "solo"), own = try cached(h, "own")
        h.integration.panelBeginUndo(CalendarPanelPendingDelete(record: solo), send: .all, offline: false,
                                     window: window, zone: utc)
        XCTAssertTrue(h.integration.panelHides(solo), "hidden during the notice")
        XCTAssertTrue(writes(h).isEmpty, "nothing sent before the notice ends")
        h.integration.panelUndo = nil
        XCTAssertFalse(h.integration.panelHides(solo), "Undo: back")

        // A second delete sends the first one's at once.
        h.integration.panelBeginUndo(CalendarPanelPendingDelete(record: solo), send: .all, offline: false,
                                     window: window, zone: utc)
        h.integration.panelBeginUndo(CalendarPanelPendingDelete(record: own), send: .all, offline: false,
                                     window: window, zone: utc)
        XCTAssertEqual(h.integration.panelDeleting.map(\.record.eventId), ["solo"])
        XCTAssertEqual(h.integration.panelUndo?.delete.record.eventId, "own")

        h.integration.panelUndo = nil

        // The notice ends: the delete goes, panel on screen or not.
        h.integration.panelUndoWindow = 0.05
        h.integration.panelBeginUndo(CalendarPanelPendingDelete(record: own), send: .all, offline: false,
                                     window: window, zone: utc)
        XCTAssertFalse(writes(h).contains { $0.url?.path.hasSuffix("/events/own") == true }, "not yet")
        await h.integration.panelUndoTimer?.value
        XCTAssertNil(h.integration.panelUndo)
        XCTAssertTrue(writes(h).contains { $0.httpMethod == "DELETE" && $0.url?.path.hasSuffix("/events/own") == true },
                      "sent when the notice ended")
        XCTAssertNil(try record(h, "own"))

        // A disconnect drops the notice: its delete is never sent.
        h.integration.panelUndoWindow = CalendarIntegration.undoWindow
        h.integration.panelBeginUndo(CalendarPanelPendingDelete(record: solo), send: .all, offline: false,
                                     window: window, zone: utc)
        await h.integration.forget(accountId: account)
        XCTAssertNil(h.integration.panelUndo)
    }

    func testReturnAndSpaceAloneOpenTheSelectedEvent() {
        XCTAssertTrue(CalendarPanelKeys.opens(keyCode: 36, modifiers: []), "Return")
        XCTAssertTrue(CalendarPanelKeys.opens(keyCode: 76, modifiers: []), "keypad Enter")
        XCTAssertTrue(CalendarPanelKeys.opens(keyCode: 49, modifiers: []), "Space")
        XCTAssertTrue(CalendarPanelKeys.opens(keyCode: 36, modifiers: [.numericPad, .function]),
                      "device flags are not modifiers")
        XCTAssertFalse(CalendarPanelKeys.opens(keyCode: 36, modifiers: .command), "⌘↩ stays the mailbox's")
        XCTAssertFalse(CalendarPanelKeys.opens(keyCode: 49, modifiers: .shift), "⇧Space stays the mailbox's")
        XCTAssertFalse(CalendarPanelKeys.opens(keyCode: 14, modifiers: []), "e: archive, the mailbox's")
    }

    func testAClickIsInsideThePanelInWindowCoordinates() {
        // A 1200 × 800 content view (title bar included), the panel the
        // right 300 points under a 52-point toolbar.
        let panel = CGRect(x: 900, y: 52, width: 300, height: 748)
        XCTAssertTrue(CalendarPanelKeys.isInside(CGPoint(x: 1000, y: 100), contentHeight: 800, panel: panel),
                      "near the bottom: AppKit's y counts from the bottom")
        XCTAssertTrue(CalendarPanelKeys.isInside(CGPoint(x: 950, y: 700), contentHeight: 800, panel: panel))
        XCTAssertFalse(CalendarPanelKeys.isInside(CGPoint(x: 950, y: 790), contentHeight: 800, panel: panel),
                       "the toolbar above the panel")
        XCTAssertFalse(CalendarPanelKeys.isInside(CGPoint(x: 400, y: 400), contentHeight: 800, panel: panel),
                       "the mail list")
    }

    func testADeleteThatDidNotGoComesBackAndIsSaid() async throws {
        let h = try await harness()
        h.replies.writeStatus = 412
        let solo = try cached(h, "solo")
        let result = await sendDelete(h, solo).value
        XCTAssertFalse(result.saved)
        XCTAssertNotNil(try record(h, "solo"))
        XCTAssertFalse(h.integration.panelHides(solo), "back on the grid")
        XCTAssertEqual(h.integration.panelNotice?.text, CalendarIntegration.notDeletedMessage(
            "Event solo", reason: CalendarIntegration.changedElsewhereMessage))
        XCTAssertTrue(h.integration.panelNotice?.text.hasPrefix("“Event solo” was not deleted.") ?? false)

        // Offline during the notice: nothing is sent, and the panel says so.
        h.integration.panelNotice = nil
        h.replies.writeStatus = 200
        let before = writes(h).count
        let offline = await sendDelete(h, solo, offline: true).value
        XCTAssertFalse(offline.saved)
        XCTAssertEqual(writes(h).count, before)
        XCTAssertFalse(h.integration.panelHides(solo))
        XCTAssertEqual(h.integration.panelNotice?.text,
                       "“Event solo” was not deleted. " + CalendarPanelPermissions.offlineNote)

        // The account disconnected while the notice ran: nothing is sent,
        // nothing said, and its notice goes with it.
        let started = h.integration.generation[account, default: 0]
        await h.integration.forget(accountId: account)
        XCTAssertNil(h.integration.panelNotice, "the notice goes with the account")
        let late = await h.integration.panelSendDelete(solo, sendUpdates: .all, offline: false, window: window,
                                                       zone: utc, started: started).value
        XCTAssertFalse(late.saved)
        XCTAssertEqual(writes(h).count, before, "no delete after a disconnect")
        XCTAssertNil(h.integration.panelNotice)

        // A request that may have reached Google is never "not deleted".
        XCTAssertEqual(CalendarIntegration.notDeletedMessage("X", reason: CalendarIntegration.unconfirmedMessage),
                       "Couldn't confirm that “X” was deleted. Check Google Calendar.")
    }
}

/// Busy / Free, visibility and notifications (DEC-131): what a save sends,
/// that guests are never asked about, who may change them, the calendar's
/// default notifications, and migration v87.
extension CalendarPanelEditTests {
    func testSettingsAreSavedWithoutTellingGuests() async throws {
        let h = try await harness()
        let own = try cached(h, "own")
        var d = CalendarEventDraft(own, zone: utc)
        XCTAssertTrue(d.busy)
        XCTAssertEqual(d.reminders, .calendarDefault)
        d.busy = false
        d.visibility = .private
        d.reminders = .edited([CalendarReminder(method: "email", minutes: 60)])
        XCTAssertNil(CalendarGuestPrompt.forUpdate(from: CalendarEventDraft(own, zone: utc), to: d),
                     "no question, though the event has guests")
        let result = await update(h, own, d, send: .all)
        XCTAssertEqual(result, CalendarPanelWriteResult(saved: true, message: nil))
        let patch = writes(h).last
        XCTAssertEqual(patch?.httpMethod, "PATCH")
        XCTAssertEqual(query(patch)["sendUpdates"], "none")
        XCTAssertEqual(patch?.value(forHTTPHeaderField: "If-Match"), "\"etag-own\"")
        XCTAssertEqual(body(patch) as NSDictionary, [
            "transparency": "transparent", "visibility": "private",
            "reminders": ["useDefault": false, "overrides": [["method": "email", "minutes": 60]]],
        ])
        // The written event is what the editor opens next.
        let saved = CalendarEventDraft(try cached(h, "own"), zone: utc)
        XCTAssertFalse(saved.busy)
        XCTAssertEqual(saved.visibility, .private)
        XCTAssertEqual(saved.reminders, d.reminders)
    }

    func testSettingsAreTheEditorsFieldsForPermissions() async throws {
        let h = try await harness()
        let invited = try cached(h, "invited")
        var d = CalendarEventDraft(invited, zone: utc)
        d.visibility = .public
        let refused = await update(h, invited, d)
        XCTAssertFalse(refused.saved)
        XCTAssertTrue(writes(h).isEmpty, "a guest's copy is not changed here")

        var tooMany = CalendarEventDraft(try cached(h, "solo"), zone: utc)
        tooMany.reminders = .edited(Array(repeating: CalendarReminder.added, count: 6))
        let problem = await update(h, try cached(h, "solo"), tooMany)
        XCTAssertEqual(problem, .refused("An event can have at most 5 notifications."))
        XCTAssertTrue(writes(h).isEmpty)
    }

    func testNotificationsTheEditorCannotWriteBackAreLeftAlone() async throws {
        let h = try await harness()
        // As the cache keeps an event whose list has a method DreaMail does
        // not know (`CalendarPanelStore.record`).
        try await h.db.write { db in
            try db.execute(sql: "UPDATE calendarPanelEvent SET remindersLossy = 1 WHERE eventId = 'solo'")
        }
        let solo = try cached(h, "solo")
        var d = CalendarEventDraft(solo, zone: utc)
        d.reminders = .edited([CalendarReminder.added])
        let refused = await update(h, solo, d)
        XCTAssertEqual(refused, .refused(CalendarIntegration.lossyTextMessage))
        XCTAssertTrue(writes(h).isEmpty, "Google's list is never replaced")

        // The other fields still save.
        d = CalendarEventDraft(solo, zone: utc)
        d.busy = false
        _ = await update(h, solo, d)
        XCTAssertEqual(body(writes(h).last) as NSDictionary, ["transparency": "transparent"])
    }

    func testACalendarsDefaultNotificationsAreKept() async throws {
        let h = try await harness()
        let calendars = try await h.db.read { try CalendarPanelCalendarRecord.fetchAll($0) }
        let me = try XCTUnwrap(calendars.first { $0.calendarId == EditFixture.account })
        XCTAssertEqual(CalendarReminders.defaults(fromCache: me.defaultReminders),
                       [CalendarReminder(method: "popup", minutes: 10)])
        let work = try XCTUnwrap(calendars.first { $0.calendarId == "work@example.com" })
        XCTAssertNil(CalendarReminders.defaults(fromCache: work.defaultReminders),
                     "Google sent none: not known, never shown as none")

        // A new event with the calendar's own: nothing sent for them.
        _ = await create(h, draft())
        XCTAssertNil(body(writes(h).last)["reminders"])
    }

    func testMigrationV87AddsTheSettingsColumnsAndEmptiesTheCache() throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q, upTo: "v86")
        let account = self.account
        try q.write { db in
            try Account(id: account, displayName: account, historyId: nil, lastSyncAt: nil,
                        senderName: "").insertIntoEarlierSchema(db)
            try CalendarStore.saveGrant(db, accountId: account, scopes: CalendarScope.events, at: Date())
            try db.execute(sql: """
                INSERT INTO calendarPanelCalendar (accountId, calendarId, name, colorHex, refreshedAt)
                VALUES (?, ?, 'Me', '#039be5', ?)
                """, arguments: [account, account, Date()])
            try db.execute(sql: """
                INSERT INTO calendarPanelEvent (accountId, calendarId, eventId, startAt, endAt, isAllDay, title,
                    location, details, organizerIsSelf, attendees, attendeesOmitted, guestsHidden, colorHex,
                    entryPoints, busyOnly)
                VALUES (?, ?, 'e', ?, ?, 0, 'T', '', '', 1, '[]', 0, 0, '#039be5', '[]', 0)
                """, arguments: [account, account, Date(), Date()])
        }
        try AppDatabase.migrator.migrate(q)
        try q.read { db in
            let columns = Set(try db.columns(in: "calendarPanelEvent").map(\.name))
            XCTAssertTrue(columns.isSuperset(of: ["transparency", "visibility", "reminders", "remindersLossy"]))
            XCTAssertTrue(Set(try db.columns(in: "calendarPanelCalendar").map(\.name)).contains("defaultReminders"))
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM calendarPanelEvent"), 0,
                           "read again with their settings at the next refresh")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM calendarPanelCalendar"), 1)
            XCTAssertNil(try Date.fetchOne(db, sql: "SELECT refreshedAt FROM calendarPanelCalendar"))
        }
    }
}
