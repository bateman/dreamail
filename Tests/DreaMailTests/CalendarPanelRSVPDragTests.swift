import XCTest
import GRDB
import Security

/// Fixed Calendar API answers for the panel's PR 4 (RSVP, drag, recurring
/// events), outside the main-actor test class so the stub transport's
/// `@Sendable` closures can read them. Example addresses only.
private enum RSVPFixture {
    static let account = "a@example.com"
    static let start = ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z")!

    static func time(_ hour: Int, _ minute: Int = 0) -> String {
        "2026-12-01T\(String(format: "%02d", hour)):\(String(format: "%02d", minute)):00Z"
    }

    static let calendarList = #"""
        {"items":[
         {"id":"a@example.com","summary":"Me","primary":true,"accessRole":"owner","backgroundColor":"#039be5","selected":true},
         {"id":"work@example.com","summary":"Work","accessRole":"owner","backgroundColor":"#33b679","selected":true},
         {"id":"holidays@example.com","summary":"Holidays","accessRole":"reader","backgroundColor":"#f4511e","selected":true}]}
        """#

    static let mine = #","organizer":{"email":"a@example.com","self":true}"#
    static let other = #","organizer":{"email":"o@example.com"}"#

    static func selfGuest(_ response: String) -> String {
        #"{"email":"a@example.com","self":true,"responseStatus":"\#(response)"}"#
    }

    static func event(_ id: String, hour: Int, _ extra: String = "", etag: String? = nil) -> String {
        #"{"id":"\#(id)","etag":"\"\#(etag ?? "etag-" + id)\"","status":"confirmed","summary":"Event \#(id)","#
            + #""start":{"dateTime":"\#(time(hour))","timeZone":"Europe/Rome"},"#
            + #""end":{"dateTime":"\#(time(hour + 1))"}\#(extra)}"#
    }

    /// The invitation the user can answer: on the primary calendar,
    /// organized by someone else, the user's own entry with `response`.
    static func invited(_ response: String) -> String {
        event("invited", hour: 11, other + #","iCalUID":"uid-invited","attendees":[\#(selfGuest(response))]"#)
    }

    static func primaryEvents(_ s: RSVPState) -> String {
        """
        {"timeZone":"UTC","items":[
        \(invited(s.answer("invited") ?? "needsAction")),
        \(event("solo", hour: 10, mine)),
        \(event("guested", hour: 16, mine + #","attendees":[{"email":"a@example.com","self":true,"organizer":true,"responseStatus":"accepted"},{"email":"g1@example.com"}]"#)),
        \(event("copy", hour: 14, other + #","creator":{"self":true},"attendees":[\#(selfGuest("needsAction"))]"#)),
        \(event("series_1", hour: 12, mine + ##","recurringEventId":"s""##, etag: s.instanceETag)),
        \(event("gseries_1", hour: 15, other + #","recurringEventId":"gs","attendees":[\#(selfGuest(s.answer("gseries_1") ?? "needsAction"))]"#)),
        {"id":"late","etag":"\\"etag-late\\"","status":"confirmed","summary":"Late"\(mine),
         "start":{"dateTime":"2026-12-01T22:00:00Z"},"end":{"dateTime":"2026-12-02T01:00:00Z"}}
        ]}
        """
    }

    static let workEvents = """
        {"timeZone":"UTC","items":[\(event("teamInvite", hour: 9, other + #","attendees":[\#(selfGuest("needsAction"))]"#))]}
        """

    static let holidayEvents = #"{"timeZone":"UTC","items":[\#(event("hol", hour: 8))]}"#

    /// The series' master: first on 20 October, in summer time (+02:00),
    /// so a new time of day is set on the wall clock, not as an offset.
    static let master = #"""
        {"id":"s","etag":"\"etag-s\"","status":"confirmed","summary":"Event series_1",
         "organizer":{"email":"a@example.com","self":true},"recurrence":["RRULE:FREQ=WEEKLY"],
         "start":{"dateTime":"2026-10-20T13:00:00+02:00","timeZone":"Europe/Rome"},
         "end":{"dateTime":"2026-10-20T14:00:00+02:00","timeZone":"Europe/Rome"}}
        """#

    static func guestMaster(_ response: String) -> String {
        #"{"id":"gs","etag":"\"etag-gs\"","status":"confirmed","organizer":{"email":"o@example.com"},"#
            + #""start":{"dateTime":"2026-10-20T15:00:00Z"},"end":{"dateTime":"2026-10-20T16:00:00Z"},"#
            + #""attendees":[\#(selfGuest(response))]}"#
    }

    /// A write's answer: the request's body over the event as listed, a
    /// new ETag.
    static func echo(_ request: URLRequest, id: String, state: RSVPState) -> String {
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        let listed = (try? JSONSerialization.jsonObject(with: Data(primaryEvents(state).utf8))) as? [String: Any]
        var event = ((listed?["items"] as? [[String: Any]]) ?? []).first { $0["id"] as? String == id }
            ?? ["id": id, "status": "confirmed", "organizer": ["email": account, "self": true],
                "start": ["dateTime": time(10)], "end": ["dateTime": time(11)]]
        event["etag"] = "\"etag-written\""
        for (key, value) in body where !(value is NSNull) { event[key] = value }
        let data = (try? JSONSerialization.data(withJSONObject: event)) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

/// What the stub has been told: the answers written, and switches for
/// failures. The closures read it.
private final class RSVPState: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: String] = [:]
    private var _instanceETag: String?
    private var _writeStatus = 200

    func answer(_ id: String) -> String? { lock.withLock { answers[id] } }
    func setAnswer(_ id: String, _ value: String) { lock.withLock { answers[id] = value } }

    /// The series instance's ETag at Google; nil is its listed one.
    var instanceETag: String? {
        get { lock.withLock { _instanceETag } }
        set { lock.withLock { _instanceETag = newValue } }
    }

    private var _instanceGone = false

    /// The series instance is no longer found (the series moved on the web).
    var instanceGone: Bool {
        get { lock.withLock { _instanceGone } }
        set { lock.withLock { _instanceGone = newValue } }
    }

    var writeStatus: Int {
        get { lock.withLock { _writeStatus } }
        set { lock.withLock { _writeStatus = newValue } }
    }
}

/// The side panel's PR 4: RSVP through the invitation card's own calendar
/// path (DEC-100) and the card and the panel showing the same answer;
/// "This event" and "All events" for edit, delete and RSVP on a series;
/// drag to move and resize in 15-minute steps; `If-Match` and 412; the
/// permission table; no write offline; the v82 migration. Hostless: stub
/// transport, Keychain and consent; nothing reaches Google, nothing is sent
/// by e-mail.
@MainActor
final class CalendarPanelRSVPDragTests: XCTestCase {
    private let account = RSVPFixture.account
    private let utc = TimeZone(identifier: "UTC")!
    private var window: DateInterval {
        DateInterval(start: RSVPFixture.start.addingTimeInterval(-7 * 86_400),
                     end: RSVPFixture.start.addingTimeInterval(31 * 86_400))
    }
    private var day: DateInterval { DateInterval(start: RSVPFixture.start, duration: 86_400) }

    private struct Harness {
        let integration: CalendarIntegration
        let db: DatabaseQueue
        let net: CalendarStubTransport
        let state: RSVPState
    }

    private func harness(scopes: [String] = CalendarScope.recommended) async throws -> Harness {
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
        let state = RSVPState()
        net.respond = { request, _ in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if path.hasSuffix("/users/me/calendarList") { return (200, RSVPFixture.calendarList, [:]) }
            if path.hasSuffix("/colors") { return (200, #"{"calendar":{},"event":{}}"#, [:]) }
            let primary = path.contains("/calendars/a@example.com/") || path.contains("/calendars/primary/")
            if method == "GET", path.hasSuffix("/events") {
                if query.contains(where: { $0.name == "iCalUID" }) {
                    let found = query.contains { $0.name == "iCalUID" && $0.value == "uid-invited" } && primary
                    return (200, found ? #"{"items":[\#(RSVPFixture.invited(state.answer("invited") ?? "needsAction"))]}"#
                        : #"{"items":[]}"#, [:])
                }
                if primary { return (200, RSVPFixture.primaryEvents(state), [:]) }
                if path.contains("/calendars/work@example.com/") { return (200, RSVPFixture.workEvents, [:]) }
                if path.contains("/calendars/holidays@example.com/") { return (200, RSVPFixture.holidayEvents, [:]) }
                return (200, #"{"timeZone":"UTC","items":[]}"#, [:])
            }
            let id = path.components(separatedBy: "/").last ?? ""
            if method == "GET" {
                switch id {
                case "s": return (200, RSVPFixture.master, [:])
                case "gs": return (200, RSVPFixture.guestMaster(state.answer("gs") ?? "needsAction"), [:])
                case "series_1" where state.instanceGone: return (404, #"{"error":{"errors":[{"reason":"notFound"}]}}"#, [:])
                default:
                    let listed = (try? JSONSerialization.jsonObject(
                        with: Data(RSVPFixture.primaryEvents(state).utf8))) as? [String: Any]
                    guard let item = ((listed?["items"] as? [[String: Any]]) ?? [])
                        .first(where: { $0["id"] as? String == id }),
                          let data = try? JSONSerialization.data(withJSONObject: item) else { return (404, "", [:]) }
                    return (200, String(decoding: data, as: UTF8.self), [:])
                }
            }
            guard state.writeStatus == 200 else {
                return (state.writeStatus, #"{"error":{"errors":[{"reason":"conditionNotMet"}]}}"#, [:])
            }
            if method == "DELETE" { return (204, "", [:]) }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            if let attendees = body?["attendees"] as? [[String: Any]],
               let mine = attendees.first(where: { $0["self"] as? Bool == true }),
               let response = mine["responseStatus"] as? String {
                state.setAnswer(id, response)
            }
            return (200, RSVPFixture.echo(request, id: id, state: state), [:])
        }
        let keychain = CalendarStubKeychain()
        let deps = CalendarIntegration.Dependencies(
            enabled: true, database: { db }, steps: CalendarStubSteps().steps,
            transport: net.transport,
            readRefreshToken: keychain.reader,
            refresh: { _ in ("access-not-real", 3600) },
            deleteRefreshToken: { _ in errSecSuccess })
        let h = Harness(integration: CalendarIntegration(dependencies: deps), db: db, net: net, state: state)
        await h.integration.panelRefresh(accountId: account, window: window, zone: utc)
        return h
    }

    private func cached(_ h: Harness, _ id: String, calendar: String = RSVPFixture.account) throws
        -> CalendarPanelEventRecord {
        try XCTUnwrap(try h.db.read {
            try CalendarPanelEventRecord.fetchOne(
                $0, key: ["accountId": self.account, "calendarId": calendar, "eventId": id])
        }, "\(id) is cached")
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

    private func at(_ hour: Double) -> Date { RSVPFixture.start.addingTimeInterval(hour * 3_600) }

    private func respond(_ h: Harness, _ r: CalendarPanelEventRecord, _ response: CalendarResponse,
                         scope: CalendarRecurrenceScope = .thisEvent,
                         offline: Bool = false) async -> CalendarPanelWriteResult {
        await h.integration.panelRespond(r, response: response, scope: scope, offline: offline,
                                         window: window, zone: utc)
    }

    private func update(_ h: Harness, _ r: CalendarPanelEventRecord, _ d: CalendarEventDraft,
                        scope: CalendarRecurrenceScope = .thisEvent, send: CalendarClient.SendUpdates = .all,
                        offline: Bool = false) async -> CalendarPanelWriteResult {
        await h.integration.panelUpdate(r, to: d, scope: scope, sendUpdates: send, offline: offline,
                                        window: window, zone: utc)
    }

    private func delete(_ h: Harness, _ r: CalendarPanelEventRecord, scope: CalendarRecurrenceScope = .thisEvent,
                        send: CalendarClient.SendUpdates = .all) async -> CalendarPanelWriteResult {
        await h.integration.panelDelete(r, scope: scope, sendUpdates: send, offline: false, window: window, zone: utc)
    }

    private func calendarRecord(_ h: Harness, _ id: String) throws -> CalendarPanelCalendarRecord {
        try XCTUnwrap(try h.db.read {
            try CalendarPanelCalendarRecord.fetchOne($0, key: ["accountId": self.account, "calendarId": id])
        })
    }

    private let saved = CalendarPanelWriteResult(saved: true, message: nil)

    // MARK: - RSVP

    func testRSVPTakesTheInvitationCardsCalendarPath() async throws {
        let h = try await harness()
        let invited = try cached(h, "invited")
        let permissions = CalendarPanelPermissions.of(invited, calendar: try calendarRecord(h, account),
                                                      canWrite: true, offline: false)
        XCTAssertTrue(permissions.isGuest && permissions.respond)
        XCTAssertNil(permissions.respondNote)
        XCTAssertFalse(permissions.editFields, "a guest answers, but does not change the event")

        let before = h.net.requests.count
        let result = await respond(h, invited, .accepted)
        XCTAssertEqual(result, saved)
        let sent = Array(h.net.requests[before...])
        let read = try XCTUnwrap(sent.first)
        XCTAssertEqual(read.httpMethod, "GET")
        XCTAssertTrue(read.url?.path.hasSuffix("/calendars/a@example.com/events/invited") ?? false)
        XCTAssertEqual(query(read)["fields"], CalendarClient.answerFields, "a fresh read, as the card's")
        let patch = try XCTUnwrap(writes(h).last)
        XCTAssertEqual(writes(h).count, 1, "one write: no e-mail, no second channel")
        XCTAssertEqual(patch.httpMethod, "PATCH")
        XCTAssertEqual(query(patch)["sendUpdates"], "all", "Google tells the organizer, once (DEC-100)")
        XCTAssertEqual(patch.value(forHTTPHeaderField: "If-Match"), "\"etag-invited\"")
        XCTAssertEqual(Array(body(patch).keys), ["attendees"], "only the user's answer changes")
        let attendees = try XCTUnwrap(body(patch)["attendees"] as? [[String: Any]])
        XCTAssertEqual(attendees.first?["responseStatus"] as? String, "accepted")
        XCTAssertEqual(try cached(h, "invited").selfResponse, "accepted", "read again after the answer")
        XCTAssertEqual(h.integration.panelAnswerRevision, 1, "an invitation card on screen looks again")

        // The card's own write for the same event: the same requests.
        let card = try await harness()
        let service = CalendarInviteService(
            client: card.integration.client(account, CalendarGrant(scopes: Set(CalendarScope.recommended))),
            grant: CalendarGrant(scopes: Set(CalendarScope.recommended)))
        let facts = CalendarInviteFacts(uid: "uid-invited", summary: "Event invited", organizerEmail: "o@example.com",
                                        span: CalendarSpan(start: at(11), end: at(12), isAllDay: false))
        let found = CalendarInviteEventRecord(
            messageId: "m1", accountId: account, calendarId: "primary", eventId: "invited", iCalUID: "uid-invited",
            organizerEmail: "o@example.com", span: facts.span, summary: "Event invited", checkedAt: Date())
        let cardBefore = card.net.requests.count
        let outcome = await service.respond(.accepted, facts: facts, event: found)
        XCTAssertTrue(outcome.calendarWritten)
        let cardSent = Array(card.net.requests[cardBefore...])
        XCTAssertEqual(cardSent.map(\.httpMethod), sent.prefix(2).map(\.httpMethod))
        XCTAssertEqual(cardSent.map { query($0) }, sent.prefix(2).map { query($0) })
        XCTAssertEqual(cardSent.map { $0.value(forHTTPHeaderField: "If-Match") },
                       sent.prefix(2).map { $0.value(forHTTPHeaderField: "If-Match") })
        XCTAssertEqual(cardSent.map { body($0) as NSDictionary }, sent.prefix(2).map { body($0) as NSDictionary })
    }

    func testRSVPIsRefusedWhereTheCardWouldAnswerByEmail() async throws {
        let h = try await harness()
        let before = h.net.requests.count
        let r1 = await respond(h, try cached(h, "copy"), .accepted)
        XCTAssertEqual(r1, .refused(CalendarPanelPermissions.copyAnswerNote),
                       "a copy: Google would tell nobody, the invitation's e-mail answers")
        let r2 = await respond(h, try cached(h, "teamInvite", calendar: "work@example.com"), .accepted)
        XCTAssertEqual(r2, .refused(CalendarPanelPermissions.otherCalendarAnswerNote),
                       "another calendar: Google's `self` is not the user there")
        let r3 = await respond(h, try cached(h, "solo"), .accepted)
        XCTAssertEqual(r3, .refused(CalendarIntegration.notAllowedMessage), "the organizer has no answer to give")
        let r4 = await respond(h, try cached(h, "invited"), .accepted, offline: true)
        XCTAssertEqual(r4, .refused(CalendarPanelPermissions.offlineNote))
        XCTAssertEqual(h.net.requests.count, before, "nothing sent, nothing queued")

        let readOnly = try await harness(scopes: [CalendarScope.eventsReadOnly, CalendarScope.calendarListReadOnly])
        let r5 = await respond(readOnly, try cached(readOnly, "invited"), .accepted)
        XCTAssertEqual(r5, .refused(CalendarPanelPermissions.noWriteNote))
    }

    func testRSVPOnASeriesAnswersTheInstanceOrTheSeries() async throws {
        let h = try await harness()
        let instance = try cached(h, "gseries_1")
        _ = await respond(h, instance, .tentative, scope: .thisEvent)
        XCTAssertTrue(writes(h).last?.url?.path.hasSuffix("/events/gseries_1") ?? false, "this event: the instance")
        _ = await respond(h, try cached(h, "gseries_1"), .declined, scope: .allEvents)
        let series = try XCTUnwrap(writes(h).last)
        XCTAssertTrue(series.url?.path.hasSuffix("/events/gs") ?? false, "all events: the series' master")
        XCTAssertEqual(query(series)["sendUpdates"], "all")
        XCTAssertEqual(series.value(forHTTPHeaderField: "If-Match"), "\"etag-gs\"", "under the master's own ETag")
    }

    func testAPreconditionFailedAnswerReadsAgain() async throws {
        let h = try await harness()
        h.state.writeStatus = 412
        let result = await respond(h, try cached(h, "invited"), .accepted)
        XCTAssertEqual(result, .refused(CalendarIntegration.changedElsewhereMessage))
        XCTAssertEqual(h.integration.panelAnswerRevision, 0)
    }

    // MARK: - Card and panel agree (§13)

    func testCardAndPanelShowTheSameAnswer() async throws {
        let h = try await harness()
        let facts = CalendarInviteFacts(uid: "uid-invited", summary: "Event invited", organizerEmail: "o@example.com",
                                        span: CalendarSpan(start: at(11), end: at(12), isAllDay: false))

        // Panel → card: the card's next look shows Google's answer.
        let first = await h.integration.check(facts, messageId: "m1", accountId: account)
        XCTAssertNil(first.findings?.calendarAnswer(for: facts), "not answered yet")
        _ = await respond(h, try cached(h, "invited"), .accepted)
        let again = await h.integration.check(facts, messageId: "m1", accountId: account)
        let findings = try XCTUnwrap(again.findings)
        XCTAssertEqual(findings.route(for: facts), .calendar(calendarId: "primary", eventId: "invited"))
        XCTAssertEqual(findings.calendarAnswer(for: facts), .accepted,
                       "the location held from before the answer was dropped")

        // Card → panel: the card answers on the calendar; the panel reads it.
        var emailed = false
        let result = await h.integration.answer(
            .declined, facts: facts, findings: findings, accountId: account, organizerIsSender: true,
            messageId: "m1") { emailed = true; return true }
        XCTAssertTrue(result.calendarWritten)
        XCTAssertFalse(emailed, "one channel: the calendar")
        XCTAssertEqual(h.integration.cardAnswerRevision, 1, "the panel is told to read again")
        await h.integration.panelRefresh(accountId: account, window: window, zone: utc)
        XCTAssertEqual(try cached(h, "invited").selfResponse, "declined")
        let last = await h.integration.check(facts, messageId: "m1", accountId: account)
        XCTAssertEqual(last.findings?.calendarAnswer(for: facts), .declined)
    }

    func testACardAnswerThatFellBackToEmailDropsGooglesEarlierAnswer() async throws {
        let h = try await harness()
        let facts = CalendarInviteFacts(uid: "uid-invited", summary: "Event invited", organizerEmail: "o@example.com",
                                        span: CalendarSpan(start: at(11), end: at(12), isAllDay: false))
        _ = await respond(h, try cached(h, "invited"), .accepted)
        let check = await h.integration.check(facts, messageId: "m1", accountId: account)
        let findings = try XCTUnwrap(check.findings)
        XCTAssertEqual(findings.calendarAnswer(for: facts), .accepted)
        h.state.writeStatus = 412
        let result = await h.integration.answer(
            .declined, facts: facts, findings: findings, accountId: account, organizerIsSender: true,
            messageId: "m1") { true }
        XCTAssertFalse(result.calendarWritten)
        XCTAssertTrue(result.emailSent)
        XCTAssertNil(result.findings?.calendarAnswer(for: facts),
                     "the card shows the answer the e-mail sent, not Google's earlier one")
    }

    func testTheCardKeepsItsOwnAnswerWhenTheEmailIsTheRoute() {
        let facts = CalendarInviteFacts(uid: "u", organizerEmail: "o@example.com",
                                        span: CalendarSpan(start: at(11), end: at(12), isAllDay: false))
        var event = CalendarInviteEventRecord(
            messageId: "m", accountId: account, calendarId: "primary", eventId: "e", iCalUID: "u",
            organizerEmail: "o@example.com", span: facts.span, checkedAt: Date(), selfResponse: "accepted")
        let grant = CalendarGrant(scopes: Set(CalendarScope.recommended))
        XCTAssertEqual(CalendarInviteFindings(event: event, grant: grant).calendarAnswer(for: facts), .accepted)
        event.isImportedCopy = true
        XCTAssertNil(CalendarInviteFindings(event: event, grant: grant).calendarAnswer(for: facts),
                     "a copy answers by e-mail: the card's stored answer stands")
        event.isImportedCopy = false
        event.selfResponse = "needsAction"
        XCTAssertNil(CalendarInviteFindings(event: event, grant: grant).calendarAnswer(for: facts))
    }

    // MARK: - Recurring events (§10.5)

    func testThisEventPatchesTheInstanceUnderItsETag() async throws {
        let h = try await harness()
        let instance = try cached(h, "series_1")
        let p = CalendarPanelPermissions.of(instance, calendar: try calendarRecord(h, account), canWrite: true,
                                            offline: false)
        XCTAssertTrue(p.editFields && p.delete && p.changeColor, "recurring events can be changed (PR 4)")
        XCTAssertTrue(p.move, "an instance moves with its whole series (DEC-129)")
        var d = CalendarEventDraft(instance, zone: utc)
        d.title = "Just this once"
        let result = await update(h, instance, d, scope: .thisEvent)
        XCTAssertEqual(result, saved)
        let patch = try XCTUnwrap(writes(h).last)
        XCTAssertTrue(patch.url?.path.hasSuffix("/events/series_1") ?? false)
        XCTAssertEqual(patch.value(forHTTPHeaderField: "If-Match"), "\"etag-series_1\"")
        XCTAssertEqual(body(patch) as NSDictionary, ["summary": "Just this once"] as NSDictionary)
    }

    func testAllEventsPatchesTheSeriesOnTheWallClockWithoutTouchingInstances() async throws {
        let h = try await harness()
        let instance = try cached(h, "series_1")
        var d = CalendarEventDraft(instance, zone: utc)
        d.title = "Weekly, renamed"
        // 13:00 → 14:30 in Rome (12:00Z → 13:30Z), and half an hour longer.
        d.start = at(13.5)
        d.end = at(15)
        let before = h.net.requests.count
        let result = await update(h, instance, d, scope: .allEvents, send: .none)
        XCTAssertEqual(result, saved)
        let sent = Array(h.net.requests[before...])
        XCTAssertTrue(sent[0].url?.path.hasSuffix("/events/series_1") ?? false, "the instance is checked first")
        XCTAssertTrue(sent[1].url?.path.hasSuffix("/events/s") ?? false, "then the master is read")
        let patch = try XCTUnwrap(writes(h).last)
        XCTAssertEqual(writes(h).count, 1)
        XCTAssertTrue(patch.url?.path.hasSuffix("/events/s") ?? false, "the series' master")
        XCTAssertEqual(patch.value(forHTTPHeaderField: "If-Match"), "\"etag-s\"", "under the master's ETag")
        XCTAssertEqual(query(patch)["sendUpdates"], "none")
        let b = body(patch)
        XCTAssertEqual(b["summary"] as? String, "Weekly, renamed")
        XCTAssertNil(b["recurrence"], "the rule is never sent: instances changed on their own keep their changes")
        XCTAssertNil(b["attendees"])
        let start = try XCTUnwrap(b["start"] as? [String: Any])
        let end = try XCTUnwrap(b["end"] as? [String: Any])
        XCTAssertEqual(start["dateTime"] as? String, "2026-10-20T12:30:00Z",
                       "the master's own date at 14:30 in Rome, summer time")
        XCTAssertEqual(start["timeZone"] as? String, "Europe/Rome")
        XCTAssertEqual(end["dateTime"] as? String, "2026-10-20T14:00:00Z", "the new length")
    }

    func testAllEventsRefusesWhatASeriesCannotTakeHere() async throws {
        let h = try await harness()
        let instance = try cached(h, "series_1")
        let before = h.net.requests.count
        var otherDay = CalendarEventDraft(instance, zone: utc)
        otherDay.start = otherDay.start.addingTimeInterval(86_400)
        otherDay.end = otherDay.end.addingTimeInterval(86_400)
        let r1 = await update(h, instance, otherDay, scope: .allEvents)
        XCTAssertEqual(r1, .refused(CalendarEventBody.seriesDayMessage))
        var allDay = CalendarEventDraft(instance, zone: utc)
        allDay.isAllDay = true
        let r2 = await update(h, instance, allDay, scope: .allEvents)
        XCTAssertEqual(r2, .refused(CalendarEventBody.seriesAllDayMessage))
        XCTAssertEqual(h.net.requests.count, before, "refused before any request")
        // The same day change on this instance alone is fine.
        let r3 = await update(h, instance, otherDay, scope: .thisEvent)
        XCTAssertEqual(r3, saved)
    }

    /// Shown in UTC, kept in New York: 03:00Z is 22:00 the day before in
    /// New York; an hour later there is the next New York day. The series'
    /// time of day is set in its own zone, so that is a day change.
    func testAllEventsRefusesADayChangeInTheEventsOwnZone() {
        var old = CalendarEventDraft(accountId: account, calendarId: account, start: at(3), end: at(4),
                                     timeZone: "America/New_York")
        old.title = "Late call"
        var new = old
        new.start = at(5.5)
        new.end = at(6.5)
        XCTAssertEqual(CalendarEventBody.seriesProblem(from: old, to: new, zone: utc),
                       CalendarEventBody.seriesDayMessage)
        new.start = at(3.5)
        new.end = at(4.5)
        XCTAssertNil(CalendarEventBody.seriesProblem(from: old, to: new, zone: utc), "same day in both zones")
    }

    func testASeriesChangedElsewhereIsNeverOverwritten() async throws {
        let h = try await harness()
        let instance = try cached(h, "series_1")
        h.state.instanceETag = "changed"
        var d = CalendarEventDraft(instance, zone: utc)
        d.title = "Stale"
        let r1 = await update(h, instance, d, scope: .allEvents)
        XCTAssertEqual(r1, .refused(CalendarIntegration.changedElsewhereMessage))
        let r2 = await delete(h, instance, scope: .allEvents)
        XCTAssertEqual(r2, .refused(CalendarIntegration.changedElsewhereMessage))
        XCTAssertTrue(writes(h).isEmpty, "nothing written over the newer series")
    }

    func testASeriesWhoseInstanceIsGoneIsNotCalledDeleted() async throws {
        let h = try await harness()
        let instance = try cached(h, "series_1")
        h.state.instanceGone = true
        let result = await delete(h, instance, scope: .allEvents)
        XCTAssertEqual(result, .refused(CalendarIntegration.changedElsewhereMessage),
                       "a read's 404 is not the delete's: the series may still be there")
        XCTAssertTrue(writes(h).isEmpty, "no DELETE sent")
        var d = CalendarEventDraft(instance, zone: utc)
        d.title = "Renamed"
        let r2 = await update(h, instance, d, scope: .allEvents)
        XCTAssertEqual(r2, .refused(CalendarIntegration.changedElsewhereMessage))
    }

    func testDeleteThisEventOrAllEvents() async throws {
        let h = try await harness()
        let instance = try cached(h, "series_1")
        let r1 = await delete(h, instance, scope: .thisEvent)
        XCTAssertEqual(r1, saved)
        let one = try XCTUnwrap(writes(h).last)
        XCTAssertEqual(one.httpMethod, "DELETE")
        XCTAssertTrue(one.url?.path.hasSuffix("/events/series_1") ?? false, "the instance is cancelled alone")
        XCTAssertEqual(one.value(forHTTPHeaderField: "If-Match"), "\"etag-series_1\"")
        XCTAssertEqual(query(one)["sendUpdates"], "none", "no guests: nobody told")

        // The stub's list still has the instance, as a Google list that
        // lags behind its own delete: the refresh does not bring it back.
        await h.integration.panelRefresh(accountId: account, window: window, zone: utc)
        let account = self.account
        let back = try await h.db.read {
            try CalendarPanelEventRecord.fetchOne(
                $0, key: ["accountId": account, "calendarId": account, "eventId": "series_1"])
        }
        XCTAssertNil(back, "deleted here: not back from an older list")

        let h2 = try await harness()
        let r2 = await delete(h2, try cached(h2, "series_1"), scope: .allEvents)
        XCTAssertEqual(r2, saved)
        let all = try XCTUnwrap(writes(h2).last)
        XCTAssertEqual(all.httpMethod, "DELETE")
        XCTAssertTrue(all.url?.path.hasSuffix("/events/s") ?? false, "the series' master")
        XCTAssertEqual(all.value(forHTTPHeaderField: "If-Match"), "\"etag-s\"")
        let left = try await h2.db.read {
            try CalendarPanelEventRecord.filter(Column("recurringEventId") == "s").fetchCount($0)
        }
        XCTAssertEqual(left, 0, "the series' instances leave the cache")
        await h2.integration.panelRefresh(accountId: account, window: window, zone: utc)
        let again = try await h2.db.read {
            try CalendarPanelEventRecord.filter(Column("recurringEventId") == "s").fetchCount($0)
        }
        XCTAssertEqual(again, 0, "nor do they come back from an older list")
    }

    func testSeriesBodiesArePure() {
        var rome = Calendar(identifier: .gregorian)
        rome.timeZone = TimeZone(identifier: "Europe/Rome")!
        let master = rome.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 9))!
        let instance = rome.date(from: DateComponents(year: 2026, month: 4, day: 6, hour: 10, minute: 15))!
        let span = CalendarEventBody.seriesTime(masterStart: master, newStart: instance,
                                                newEnd: instance.addingTimeInterval(45 * 60),
                                                eventZone: rome.timeZone)
        XCTAssertEqual(rome.dateComponents([.year, .month, .day, .hour, .minute], from: span.start),
                       DateComponents(year: 2026, month: 3, day: 2, hour: 10, minute: 15),
                       "winter master, summer instance: 10:15 on the wall clock")
        XCTAssertEqual(span.duration, 45 * 60)
    }

    // MARK: - Calendar, zone and rule of a series (DEC-129)

    func testAllEventsMovesTheWholeSeriesUnderTheMastersETag() async throws {
        let h = try await harness()
        let instance = try cached(h, "series_1")
        var d = CalendarEventDraft(instance, zone: utc)
        d.calendarId = "work@example.com"
        let result = await update(h, instance, d, scope: .allEvents)
        XCTAssertEqual(result, saved)
        XCTAssertEqual(writes(h).count, 1, "nothing else changed: no patch")
        let move = try XCTUnwrap(writes(h).last)
        XCTAssertEqual(move.httpMethod, "POST")
        XCTAssertTrue(move.url?.path.hasSuffix("/calendars/a@example.com/events/s/move") ?? false,
                      "the series' master, not the instance")
        XCTAssertEqual(query(move)["destination"], "work@example.com")
        XCTAssertEqual(query(move)["sendUpdates"], "none", "a move tells nobody")
        XCTAssertEqual(move.value(forHTTPHeaderField: "If-Match"), "\"etag-s\"")
        XCTAssertNil(move.httpBody, "events.move has no body")
        let account = self.account
        let left = try await h.db.read {
            try CalendarPanelEventRecord.filter(Column("calendarId") == account)
                .filter(Column("recurringEventId") == "s").fetchCount($0)
        }
        XCTAssertEqual(left, 0, "its events left the calendar, and an older list does not bring them back")
    }

    func testAChangeAndAMoveOfASeriesPatchThenMoveUnderTheNewETag() async throws {
        let h = try await harness()
        let instance = try cached(h, "series_1")
        var d = CalendarEventDraft(instance, zone: utc)
        d.calendarId = "work@example.com"
        d.title = "Weekly, moved"
        let result = await update(h, instance, d, scope: .allEvents, send: .none)
        XCTAssertEqual(result, saved)
        let last = writes(h).suffix(2)
        XCTAssertEqual(last.map(\.httpMethod), ["PATCH", "POST"])
        XCTAssertTrue(last.first?.url?.path.hasSuffix("/events/s") ?? false)
        XCTAssertEqual(body(last.first) as NSDictionary, ["summary": "Weekly, moved"] as NSDictionary)
        XCTAssertTrue(last.last?.url?.path.hasSuffix("/events/s/move") ?? false)
        XCTAssertEqual(last.last?.value(forHTTPHeaderField: "If-Match"), "\"etag-written\"",
                       "the move goes under the patch's ETag")
    }

    func testThisEventNeverMovesOrChangesTheRuleOfASeries() async throws {
        let h = try await harness()
        let instance = try cached(h, "series_1")
        var moved = CalendarEventDraft(instance, zone: utc)
        moved.calendarId = "work@example.com"
        let r1 = await update(h, instance, moved, scope: .thisEvent)
        XCTAssertEqual(r1, .refused(CalendarEventBody.seriesMoveMessage))
        var ruled = CalendarEventDraft(instance, zone: utc)
        ruled.repeats = .daily
        ruled.repeatEdited = true
        let r2 = await update(h, instance, ruled, scope: .thisEvent)
        XCTAssertEqual(r2, .refused(CalendarEventBody.seriesRepeatMessage))
        let r3 = await update(h, instance, ruled, scope: .thisAndFollowing)
        XCTAssertEqual(r3, .refused(CalendarEventBody.seriesRepeatMessage))
        var holiday = CalendarEventDraft(instance, zone: utc)
        holiday.calendarId = "holidays@example.com"
        let r4 = await update(h, instance, holiday, scope: .allEvents)
        XCTAssertEqual(r4, .refused(CalendarPanelPermissions.readOnlyNote), "never to a read-only calendar")
        XCTAssertTrue(writes(h).isEmpty, "refused before any request")
    }

    func testAllEventsWritesThePickedRuleOverTheMastersLines() async throws {
        let h = try await harness()
        let instance = try cached(h, "series_1")
        var d = CalendarEventDraft(instance, zone: utc)
        // Tuesday 1 December 2026, 13:00 in Rome: the first Tuesday.
        d.repeats = .monthly
        d.repeatEdited = true
        let result = await update(h, instance, d, scope: .allEvents)
        XCTAssertEqual(result, saved)
        let patch = try XCTUnwrap(writes(h).last)
        XCTAssertTrue(patch.url?.path.hasSuffix("/events/s") ?? false, "the series' master")
        XCTAssertEqual(patch.value(forHTTPHeaderField: "If-Match"), "\"etag-s\"")
        XCTAssertEqual(body(patch) as NSDictionary, ["recurrence": ["RRULE:FREQ=MONTHLY;BYDAY=1TU"]] as NSDictionary,
                       "the rule alone: no time, no instance")
    }

    func testAllEventsTakesANewZoneKeepingTheClock() async throws {
        let h = try await harness()
        let instance = try cached(h, "series_1")
        XCTAssertEqual(instance.timeZone, "Europe/Rome")
        // 13:00 in Rome becomes 13:00 in New York.
        let d = CalendarEventDraft(instance, zone: utc).movingZone(to: "America/New_York")
        let result = await update(h, instance, d, scope: .allEvents, send: .none)
        XCTAssertEqual(result, saved)
        let b = body(try XCTUnwrap(writes(h).last))
        let start = try XCTUnwrap(b["start"] as? [String: Any])
        let end = try XCTUnwrap(b["end"] as? [String: Any])
        XCTAssertEqual(start["timeZone"] as? String, "America/New_York", "one zone for start and end")
        XCTAssertEqual(end["timeZone"] as? String, "America/New_York")
        XCTAssertEqual(start["dateTime"] as? String, "2026-10-20T17:00:00Z",
                       "the master's own date, 13:00 in New York (summer time)")
        XCTAssertEqual(end["dateTime"] as? String, "2026-10-20T18:00:00Z")
        XCTAssertNil(b["recurrence"])
    }

    func testTheSeriesRuleIsReadForTheMenu() async throws {
        let h = try await harness()
        let instance = try cached(h, "series_1")
        let lines = await h.integration.panelSeriesRecurrence(instance, offline: false)
        XCTAssertEqual(lines, ["RRULE:FREQ=WEEKLY"])
        let offline = await h.integration.panelSeriesRecurrence(instance, offline: true)
        XCTAssertNil(offline, "nothing is read offline")
        let single = await h.integration.panelSeriesRecurrence(try cached(h, "solo"), offline: false)
        XCTAssertNil(single, "a single event has no series")
        XCTAssertTrue(writes(h).isEmpty, "a read only")
    }

    // MARK: - Drag (§10.6)

    func testDragSnapsToFifteenMinutesInsideTheDay() {
        let start = at(10), end = at(11)
        func moved(_ dy: CGFloat) -> DateInterval { CalendarPanelDrag.moved(start: start, end: end, by: dy, day: day) }
        XCTAssertEqual(moved(5), DateInterval(start: start, end: end), "under half a step: no move")
        XCTAssertEqual(moved(20).start, at(10.5), "25 minutes snaps to 10:30")
        XCTAssertEqual(moved(-12).start, at(9.75))
        XCTAssertEqual(moved(20).duration, 3_600, "the length is kept")
        XCTAssertEqual(moved(-10_000).start, day.start, "not before midnight")
        XCTAssertEqual(moved(10_000).end, day.end, "not past the day")

        func resized(_ dy: CGFloat) -> DateInterval {
            CalendarPanelDrag.resized(start: start, end: end, by: dy, day: day)
        }
        XCTAssertEqual(resized(24).end, at(11.5))
        XCTAssertEqual(resized(24).start, start, "the start stays")
        XCTAssertEqual(resized(-1_000).end, at(10.25), "at least 15 minutes")
        XCTAssertEqual(resized(10_000).end, day.end)

        // A 25-hour day: steps are time since midnight, as the grid's.
        var rome = Calendar(identifier: .gregorian)
        rome.timeZone = TimeZone(identifier: "Europe/Rome")!
        let long = CalendarDayLayout.day(containing: rome.date(from: DateComponents(year: 2026, month: 10, day: 25))!,
                                         calendar: rome)
        XCTAssertEqual(long.duration, 25 * 3_600)
        let late = CalendarPanelDrag.moved(start: long.start.addingTimeInterval(23 * 3_600),
                                           end: long.start.addingTimeInterval(24 * 3_600), by: 1_000, day: long)
        XCTAssertEqual(late.end, long.end, "the 25th hour is reachable")
    }

    func testDragIsOfferedOnlyWhereTheTimeMayChange() async throws {
        let h = try await harness()
        let me = try calendarRecord(h, account)
        func can(_ id: String, calendar: CalendarPanelCalendarRecord? = nil, offline: Bool = false,
                 canWrite: Bool = true) throws -> Bool {
            let calendarId = calendar?.calendarId ?? account
            let record = try cached(h, id, calendar: calendarId)
            let p = CalendarPanelPermissions.of(record, calendar: calendar ?? me, canWrite: canWrite, offline: offline)
            return CalendarPanelDrag.canDrag(CalendarDayEvent(record, calendarName: "C"), day: day, permissions: p)
        }
        XCTAssertTrue(try can("solo"))
        XCTAssertTrue(try can("series_1"), "an instance: the series question follows the drop")
        XCTAssertFalse(try can("solo", offline: true), "never offline")
        XCTAssertFalse(try can("solo", canWrite: false))
        XCTAssertFalse(try can("invited"), "a guest's event")
        XCTAssertFalse(try can("hol", calendar: try calendarRecord(h, "holidays@example.com")), "read-only")
        XCTAssertFalse(try can("late"), "crosses midnight: not in a day view")
        var locked = try cached(h, "solo")
        locked.locked = true
        XCTAssertFalse(CalendarPanelDrag.canDrag(
            CalendarDayEvent(locked, calendarName: "C"), day: day,
            permissions: CalendarPanelPermissions.of(locked, calendar: me, canWrite: true, offline: false)))
    }

    func testADropSendsOnlyTheNewTimesUnderTheETag() async throws {
        let h = try await harness()
        let solo = try cached(h, "solo")
        let span = CalendarPanelDrag.moved(start: solo.startAt, end: solo.endAt, by: 72, day: day)
        var d = CalendarEventDraft(solo, zone: utc)
        d.start = span.start
        d.end = span.end
        XCTAssertNil(CalendarGuestPrompt.forUpdate(from: CalendarEventDraft(solo, zone: utc), to: d),
                     "no guests: no prompt")
        let r1 = await update(h, solo, d, send: .none)
        XCTAssertEqual(r1, saved)
        let move = try XCTUnwrap(writes(h).last)
        XCTAssertEqual(move.httpMethod, "PATCH")
        XCTAssertEqual(move.value(forHTTPHeaderField: "If-Match"), "\"etag-solo\"")
        XCTAssertEqual(Set(body(move).keys), ["start", "end"])
        XCTAssertEqual((body(move)["start"] as? [String: Any])?["dateTime"] as? String, RSVPFixture.time(11, 30))
        XCTAssertEqual((body(move)["end"] as? [String: Any])?["dateTime"] as? String, RSVPFixture.time(12, 30))
        XCTAssertEqual((body(move)["start"] as? [String: Any])?["timeZone"] as? String, "Europe/Rome",
                       "the event's own zone")

        let guested = try cached(h, "guested")
        let longer = CalendarPanelDrag.resized(start: guested.startAt, end: guested.endAt, by: 24, day: day)
        var g = CalendarEventDraft(guested, zone: utc)
        g.end = longer.end
        XCTAssertEqual(CalendarGuestPrompt.forUpdate(from: CalendarEventDraft(guested, zone: utc), to: g), .update,
                       "with guests, Gmail's question")
        let r2 = await update(h, guested, g, send: .all)
        XCTAssertEqual(r2, saved)
        let resize = try XCTUnwrap(writes(h).last)
        XCTAssertEqual(query(resize)["sendUpdates"], "all")
        XCTAssertEqual((body(resize)["end"] as? [String: Any])?["dateTime"] as? String, RSVPFixture.time(17, 30))
    }

    func testAFailedDropLeavesTheEventWhereItWas() async throws {
        let h = try await harness()
        let solo = try cached(h, "solo")
        h.state.writeStatus = 412
        var d = CalendarEventDraft(solo, zone: utc)
        d.start = at(13)
        d.end = at(14)
        let result = await update(h, solo, d)
        XCTAssertEqual(result, .refused(CalendarIntegration.changedElsewhereMessage))
        XCTAssertEqual(try cached(h, "solo").startAt, solo.startAt, "the cache keeps Google's time")
    }

    func testNoDropNoAnswerOffline() async throws {
        let h = try await harness()
        let before = h.net.requests.count
        let solo = try cached(h, "solo")
        var d = CalendarEventDraft(solo, zone: utc)
        d.start = at(12)
        d.end = at(13)
        let r1 = await update(h, solo, d, offline: true)
        XCTAssertEqual(r1, .refused(CalendarPanelPermissions.offlineNote))
        let instance = try cached(h, "series_1")
        let r2 = await update(h, instance, CalendarEventDraft(instance, zone: utc), scope: .allEvents, offline: true)
        XCTAssertEqual(r2, .refused(CalendarPanelPermissions.offlineNote))
        let r3 = await respond(h, try cached(h, "gseries_1"), .accepted, scope: .allEvents, offline: true)
        XCTAssertEqual(r3, .refused(CalendarPanelPermissions.offlineNote))
        XCTAssertEqual(h.net.requests.count, before, "no request at all, and no queue (DEC-110)")
    }

    // MARK: - Migration v82

    func testMigrationV82AddsTheCopyColumnAndEmptiesTheCache() throws {
        let q = try DatabaseQueue()
        try AppDatabase.migrator.migrate(q, upTo: "v81")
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
                VALUES (?, ?, 'e', ?, ?, 0, 'T', '', '', 0, '[]', 0, 0, '#039be5', '[]', 0)
                """, arguments: [account, account, Date(), Date()])
        }
        try AppDatabase.migrator.migrate(q)
        try q.read { db in
            XCTAssertTrue(try db.columns(in: "calendarPanelEvent").map(\.name).contains("importedCopy"))
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM calendarPanelEvent"), 0,
                           "read again, with the flag, at the next refresh")
            XCTAssertNil(try Date.fetchOne(db, sql: "SELECT refreshedAt FROM calendarPanelCalendar"))
        }
    }

    func testCopiesAreMarkedFromGooglesEvent() async throws {
        let h = try await harness()
        XCTAssertTrue(try cached(h, "copy").importedCopy, "created by the user, organized by someone else")
        XCTAssertFalse(try cached(h, "invited").importedCopy)
    }
}
