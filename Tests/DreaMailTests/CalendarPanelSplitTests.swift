import XCTest
import GRDB
import Security

/// Fixed Calendar API answers for "This and following events" (PR 5):
/// a weekly series in Rome (first on Tuesday 20 October 2026, 13:00,
/// twenty events), its instance of Tuesday 1 December, one deleted
/// instance after it (15 December), and a second series whose first event
/// is the one in the window. Example addresses only.
private enum SplitFixture {
    static let account = "a@example.com"
    static let start = ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z")!
    static let instanceId = "s_20261201T120000Z"
    static let rule = "RRULE:FREQ=WEEKLY;COUNT=20;BYDAY=TU"

    static let calendarList = #"""
        {"items":[{"id":"a@example.com","summary":"Me","primary":true,"accessRole":"owner",
         "backgroundColor":"#039be5","selected":true,"timeZone":"Europe/Rome"}]}
        """#

    static let instance = #"""
        {"id":"s_20261201T120000Z","etag":"\"etag-i\"","status":"confirmed","summary":"Weekly",
         "description":"<b>Agenda</b>","recurringEventId":"s",
         "originalStartTime":{"dateTime":"2026-12-01T13:00:00+01:00","timeZone":"Europe/Rome"},
         "start":{"dateTime":"2026-12-01T12:00:00Z","timeZone":"Europe/Rome"},
         "end":{"dateTime":"2026-12-01T13:00:00Z","timeZone":"Europe/Rome"},
         "organizer":{"email":"a@example.com","self":true},
         "attendees":[{"email":"a@example.com","self":true,"organizer":true,"responseStatus":"accepted"},
                      {"email":"g1@example.com","displayName":"G One","responseStatus":"accepted"}],
         "reminders":{"useDefault":false,"overrides":[{"method":"popup","minutes":5}]},
         "conferenceData":{"conferenceId":"abc-defg-hij","conferenceSolution":{"key":{"type":"hangoutsMeet"}},
           "entryPoints":[{"entryPointType":"video","uri":"https://meet.google.com/abc-defg-hij"}]}}
        """#

    /// The other series: its first event is the one on screen.
    static let firstInstance = #"""
        {"id":"f_20261201","etag":"\"etag-f1\"","status":"confirmed","summary":"Daily","recurringEventId":"f",
         "originalStartTime":{"date":"2026-12-01"},"start":{"date":"2026-12-01"},"end":{"date":"2026-12-02"},
         "organizer":{"email":"a@example.com","self":true}}
        """#

    static let firstMaster = #"""
        {"id":"f","etag":"\"etag-f\"","status":"confirmed","summary":"Daily","recurrence":["RRULE:FREQ=DAILY"],
         "start":{"date":"2026-12-01"},"end":{"date":"2026-12-02"},"organizer":{"email":"a@example.com","self":true}}
        """#

    static func master(_ recurrence: [String]) -> String {
        let lines = recurrence.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"id":"s","etag":"\"etag-s\"","status":"confirmed","summary":"Weekly","#
            + #""organizer":{"email":"a@example.com","self":true},"recurrence":[\#(lines)],"#
            + #""start":{"dateTime":"2026-10-20T13:00:00+02:00","timeZone":"Europe/Rome"},"#
            + #""end":{"dateTime":"2026-10-20T14:00:00+02:00","timeZone":"Europe/Rome"}}"#
    }

    static let cancelled = #"""
        {"id":"s_20261215T120000Z","status":"cancelled",
         "originalStartTime":{"dateTime":"2026-12-15T13:00:00+01:00","timeZone":"Europe/Rome"}}
        """#

    /// An event of the series changed on its own (22 December, moved).
    static let changed = #"""
        {"id":"s_20261222T120000Z","etag":"\"etag-c\"","status":"confirmed",
         "originalStartTime":{"dateTime":"2026-12-22T13:00:00+01:00","timeZone":"Europe/Rome"},
         "start":{"dateTime":"2026-12-23T12:00:00Z"},"end":{"dateTime":"2026-12-23T13:00:00Z"}}
        """#
}

/// What the stub has been told, and switches for failures.
private final class SplitState: @unchecked Sendable {
    private let lock = NSLock()
    private var _recurrence = [SplitFixture.rule]
    private var _insertStatus = 200
    private var _patchStatus = 200
    /// Google keeps the changed event after the rule ends.
    private var _leftover = false
    /// The patch is applied, then its answer is lost (`patchStatus`).
    private var _appliedBeforeFailing = false

    var recurrence: [String] {
        get { lock.withLock { _recurrence } }
        set { lock.withLock { _recurrence = newValue } }
    }
    var insertStatus: Int {
        get { lock.withLock { _insertStatus } }
        set { lock.withLock { _insertStatus = newValue } }
    }
    var patchStatus: Int {
        get { lock.withLock { _patchStatus } }
        set { lock.withLock { _patchStatus = newValue } }
    }
    /// Google stores the rule's parts in another order.
    private var _reorders = false
    var reorders: Bool {
        get { lock.withLock { _reorders } }
        set { lock.withLock { _reorders = newValue } }
    }
    var appliedBeforeFailing: Bool {
        get { lock.withLock { _appliedBeforeFailing } }
        set { lock.withLock { _appliedBeforeFailing = newValue } }
    }
    var leftover: Bool {
        get { lock.withLock { _leftover } }
        set { lock.withLock { _leftover = newValue } }
    }
}

/// "This and following events" (PR 5, §10.5) through the integration:
/// the reads, the new series' insert, the master's `UNTIL` patch under its
/// ETag, the roll-back when the patch fails (never two series over the
/// same days), the delete (the patch alone), the series' first event, and
/// the events changed on their own after the split. Hostless: stub
/// transport, Keychain and consent; nothing reaches Google.
@MainActor
final class CalendarPanelSplitTests: XCTestCase {
    private let account = SplitFixture.account
    private let utc = TimeZone(identifier: "UTC")!
    private var window: DateInterval {
        DateInterval(start: SplitFixture.start.addingTimeInterval(-7 * 86_400),
                     end: SplitFixture.start.addingTimeInterval(31 * 86_400))
    }

    private struct Harness {
        let integration: CalendarIntegration
        let db: DatabaseQueue
        let net: CalendarStubTransport
        let state: SplitState
    }

    private func harness() async throws -> Harness {
        let db = try DatabaseQueue()
        try AppDatabase.migrator.migrate(db)
        let account = self.account
        try await db.write { db in
            try Account(id: account, displayName: account, historyId: nil, lastSyncAt: nil,
                        senderName: "").insert(db)
            try CalendarStore.saveGrant(db, accountId: account,
                                        scopes: CalendarScope.recommended.joined(separator: " "), at: Date())
        }
        let net = CalendarStubTransport()
        let state = SplitState()
        net.respond = { request, _ in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            let query = Dictionary((URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            if path.hasSuffix("/users/me/calendarList") { return (200, SplitFixture.calendarList, [:]) }
            if path.hasSuffix("/colors") { return (200, #"{"calendar":{},"event":{}}"#, [:]) }
            if method == "GET", path.hasSuffix("/events") {
                return (200, #"{"timeZone":"Europe/Rome","items":[\#(SplitFixture.instance),"#
                    + #"\#(SplitFixture.firstInstance)]}"#, [:])
            }
            if method == "GET", path.hasSuffix("/instances") {
                if query["showDeleted"] == "true" { return (200, #"{"items":[\#(SplitFixture.cancelled)]}"#, [:]) }
                return (200, state.leftover ? #"{"items":[\#(SplitFixture.changed)]}"# : #"{"items":[]}"#, [:])
            }
            let id = path.components(separatedBy: "/").last ?? ""
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            switch (method, id) {
            case ("GET", "s"): return (200, SplitFixture.master(state.recurrence), [:])
            case ("GET", "f"): return (200, SplitFixture.firstMaster, [:])
            case ("GET", SplitFixture.instanceId): return (200, SplitFixture.instance, [:])
            case ("GET", "f_20261201"): return (200, SplitFixture.firstInstance, [:])
            case ("GET", _): return (404, #"{"error":{"errors":[{"reason":"notFound"}]}}"#, [:])
            case ("POST", "events"):
                guard state.insertStatus == 200 else { return (state.insertStatus, "{}", [:]) }
                var made = body ?? [:]
                made["etag"] = "\"etag-new\""
                made["status"] = "confirmed"
                made["organizer"] = ["email": SplitFixture.account, "self": true]
                let data = (try? JSONSerialization.data(withJSONObject: made)) ?? Data()
                return (200, String(decoding: data, as: UTF8.self), [:])
            case ("PATCH", "s"):
                if state.appliedBeforeFailing {
                    let lines = body?["recurrence"] as? [String] ?? state.recurrence
                    state.recurrence = state.reorders ? lines.map {
                        "RRULE:" + $0.dropFirst(6).split(separator: ";").reversed().joined(separator: ";")
                    } : lines
                }
                guard state.patchStatus == 200 else {
                    return (state.patchStatus, #"{"error":{"errors":[{"reason":"conditionNotMet"}]}}"#, [:])
                }
                state.recurrence = body?["recurrence"] as? [String] ?? state.recurrence
                return (200, SplitFixture.master(state.recurrence), [:])
            case ("DELETE", _):
                return (204, "", [:])
            default:
                return (404, "{}", [:])
            }
        }
        let keychain = CalendarStubKeychain()
        let deps = CalendarIntegration.Dependencies(
            enabled: true, database: { db }, steps: CalendarStubSteps().steps,
            transport: net.transport, readRefreshToken: keychain.reader,
            refresh: { _ in ("access-not-real", 3600) }, deleteRefreshToken: { _ in errSecSuccess })
        let h = Harness(integration: CalendarIntegration(dependencies: deps), db: db, net: net, state: state)
        await h.integration.panelRefresh(accountId: account, window: window, zone: utc)
        return h
    }

    private func cached(_ h: Harness, _ id: String) throws -> CalendarPanelEventRecord {
        try XCTUnwrap(try h.db.read {
            try CalendarPanelEventRecord.fetchOne(
                $0, key: ["accountId": self.account, "calendarId": self.account, "eventId": id])
        }, "\(id) is cached")
    }

    private func writes(_ h: Harness, from index: Int = 0) -> [URLRequest] {
        h.net.requests[index...].filter { $0.httpMethod != "GET" }
    }

    private func body(_ request: URLRequest?) -> [String: Any] {
        request?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
    }

    private func query(_ request: URLRequest?) -> [String: String] {
        guard let url = request?.url,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return [:] }
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    /// Renamed, and an hour later on the same day (14:00 in Rome).
    private func edited(_ record: CalendarPanelEventRecord) -> CalendarEventDraft {
        var d = CalendarEventDraft(record, zone: utc)
        d.title = "Weekly v2"
        d.start = d.start.addingTimeInterval(3_600)
        d.end = d.end.addingTimeInterval(3_600)
        return d
    }

    private func update(_ h: Harness, _ r: CalendarPanelEventRecord, _ d: CalendarEventDraft,
                        send: CalendarClient.SendUpdates = .all) async -> CalendarPanelWriteResult {
        await h.integration.panelUpdate(r, to: d, scope: .thisAndFollowing, sendUpdates: send, offline: false,
                                        window: window, zone: utc)
    }

    private let saved = CalendarPanelWriteResult(saved: true, message: nil)

    // MARK: - Edit

    func testAnEditMakesANewSeriesThenEndsTheOldOne() async throws {
        let h = try await harness()
        let instance = try cached(h, SplitFixture.instanceId)
        let before = h.net.requests.count
        let result = await update(h, instance, edited(instance))
        XCTAssertEqual(result, saved)
        let sent = writes(h, from: before)
        XCTAssertEqual(sent.map { $0.httpMethod ?? "" }, ["POST", "PATCH"], "the insert first, then the old rule ends")

        let insert = sent[0]
        XCTAssertEqual(query(insert)["sendUpdates"], "all", "guests are invited to the new series")
        XCTAssertEqual(query(insert)["conferenceDataVersion"], "1", "the Meet link is kept")
        let b = body(insert)
        let id = try XCTUnwrap(b["id"] as? String)
        XCTAssertNotEqual(id, "s", "a new event")
        XCTAssertTrue(id.allSatisfy { "0123456789abcdef".contains($0) }, "Google's base32hex")
        XCTAssertEqual(b["recurrence"] as? [String],
                       ["RRULE:FREQ=WEEKLY;COUNT=14;BYDAY=TU", "EXDATE;TZID=Europe/Rome:20261215T140000"],
                       "twenty less the six before; the deleted 15 December stays deleted, at the new time")
        XCTAssertEqual(b["summary"] as? String, "Weekly v2")
        XCTAssertEqual(b["description"] as? String, "<b>Agenda</b>", "Google's own text, not the cache's")
        XCTAssertEqual((b["start"] as? [String: Any])?["dateTime"] as? String, "2026-12-01T13:00:00Z")
        XCTAssertEqual((b["start"] as? [String: Any])?["timeZone"] as? String, "Europe/Rome")
        XCTAssertNotNil(b["reminders"], "the instance's reminders")
        let attendees = try XCTUnwrap(b["attendees"] as? [[String: Any]])
        XCTAssertEqual(attendees.count, 2)
        XCTAssertEqual(attendees[0]["responseStatus"] as? String, "accepted", "the user's own answer stays")
        XCTAssertNil(attendees[1]["responseStatus"], "a guest answers the new series again")
        XCTAssertEqual(attendees[1]["displayName"] as? String, "G One")
        XCTAssertNil((b["conferenceData"] as? [String: Any])?["createRequest"])

        let patch = sent[1]
        XCTAssertTrue(patch.url?.path.hasSuffix("/events/s") ?? false, "the series' master")
        XCTAssertEqual(patch.value(forHTTPHeaderField: "If-Match"), "\"etag-s\"")
        XCTAssertEqual(query(patch)["sendUpdates"], "all")
        XCTAssertEqual(body(patch) as NSDictionary,
                       ["recurrence": ["RRULE:FREQ=WEEKLY;BYDAY=TU;UNTIL=20261201T115959Z"]] as NSDictionary,
                       "only the rule: UNTIL in UTC one second before 13:00 in Rome, no COUNT beside it")
    }

    func testAFailedPatchDeletesTheNewSeriesAgain() async throws {
        let h = try await harness()
        let instance = try cached(h, SplitFixture.instanceId)
        h.state.patchStatus = 412
        let before = h.net.requests.count
        let result = await update(h, instance, edited(instance), send: .none)
        XCTAssertEqual(result, .refused(CalendarIntegration.changedElsewhereMessage))
        let sent = writes(h, from: before)
        XCTAssertEqual(sent.map { $0.httpMethod ?? "" }, ["POST", "PATCH", "DELETE"])
        let newId = try XCTUnwrap(body(sent[0])["id"] as? String)
        XCTAssertTrue(sent[2].url?.path.hasSuffix("/events/\(newId)") ?? false, "the new series goes again")
        XCTAssertEqual(sent[2].value(forHTTPHeaderField: "If-Match"), "\"etag-new\"")
        XCTAssertEqual(query(sent[2])["sendUpdates"], "none", "as it was made")
        XCTAssertEqual(h.state.recurrence, [SplitFixture.rule], "the original series as it was")
    }

    /// A 503 may have gone: the master is read back. Ended means saved.
    func testAnUnconfirmedPatchIsReadBack() async throws {
        let h = try await harness()
        let instance = try cached(h, SplitFixture.instanceId)
        h.state.patchStatus = 503
        let r1 = await update(h, instance, edited(instance))
        XCTAssertEqual(r1.saved, false)
        XCTAssertTrue(writes(h).contains { $0.httpMethod == "DELETE" }, "unchanged at Google: undone")

        let h2 = try await harness()
        let instance2 = try cached(h2, SplitFixture.instanceId)
        h2.state.patchStatus = 503
        h2.state.appliedBeforeFailing = true
        let r2 = await update(h2, instance2, edited(instance2))
        XCTAssertEqual(r2, saved)
        XCTAssertFalse(writes(h2).contains { $0.httpMethod == "DELETE" }, "Google ended the rule: nothing undone")
        XCTAssertEqual(h2.state.recurrence, ["RRULE:FREQ=WEEKLY;BYDAY=TU;UNTIL=20261201T115959Z"])

        // Ended, but written Google's own way: neither the lines sent nor
        // those before. Unknown: nothing is undone, the panel says so.
        let h3 = try await harness()
        let instance3 = try cached(h3, SplitFixture.instanceId)
        h3.state.patchStatus = 503
        h3.state.appliedBeforeFailing = true
        h3.state.reorders = true
        let r3 = await update(h3, instance3, edited(instance3))
        XCTAssertEqual(r3, .refused(CalendarIntegration.unconfirmedMessage))
        XCTAssertFalse(writes(h3).contains { $0.httpMethod == "DELETE" }, "the new series is never deleted on a guess")
    }

    func testARefusedInsertWritesNothingElse() async throws {
        let h = try await harness()
        let instance = try cached(h, SplitFixture.instanceId)
        h.state.insertStatus = 400
        let before = h.net.requests.count
        let result = await update(h, instance, edited(instance))
        XCTAssertFalse(result.saved)
        XCTAssertFalse(writes(h, from: before).contains { $0.httpMethod == "PATCH" }, "the old series untouched")
    }

    func testAnEventChangedElsewhereIsNeverSplit() async throws {
        let h = try await harness()
        var instance = try cached(h, SplitFixture.instanceId)
        instance.etag = "\"older\""
        let before = h.net.requests.count
        let result = await update(h, instance, edited(instance))
        XCTAssertEqual(result, .refused(CalendarIntegration.changedElsewhereMessage))
        XCTAssertTrue(writes(h, from: before).isEmpty)
    }

    func testChangedEventsLeftAfterTheSplitAreRemovedWithoutTellingAnyone() async throws {
        let h = try await harness()
        let instance = try cached(h, SplitFixture.instanceId)
        h.state.leftover = true
        let result = await update(h, instance, edited(instance))
        XCTAssertEqual(result, saved)
        let removed = try XCTUnwrap(writes(h).last)
        XCTAssertEqual(removed.httpMethod, "DELETE")
        XCTAssertTrue(removed.url?.path.hasSuffix("/events/s_20261222T120000Z") ?? false)
        XCTAssertEqual(query(removed)["sendUpdates"], "none")
        XCTAssertEqual(removed.value(forHTTPHeaderField: "If-Match"), "\"etag-c\"")
    }

    // MARK: - Delete

    func testDeleteThisAndFollowingOnlyEndsTheRule() async throws {
        let h = try await harness()
        let instance = try cached(h, SplitFixture.instanceId)
        let before = h.net.requests.count
        let result = await h.integration.panelDelete(instance, scope: .thisAndFollowing, sendUpdates: .all,
                                                     offline: false, window: window, zone: utc)
        XCTAssertEqual(result, saved)
        let sent = writes(h, from: before)
        XCTAssertEqual(sent.map { $0.httpMethod ?? "" }, ["PATCH"], "no insert, no delete")
        XCTAssertEqual(query(sent[0])["sendUpdates"], "all", "the guests' choice")
        XCTAssertEqual(body(sent[0])["recurrence"] as? [String],
                       ["RRULE:FREQ=WEEKLY;BYDAY=TU;UNTIL=20261201T115959Z"])
    }

    func testAPendingDeleteHidesOnlyThisAndTheFollowingEvents() throws {
        func record(_ id: String, day: Double) -> CalendarPanelEventRecord {
            CalendarPanelEventRecord(
                accountId: account, calendarId: account, eventId: id,
                startAt: SplitFixture.start.addingTimeInterval(day * 86_400),
                endAt: SplitFixture.start.addingTimeInterval(day * 86_400 + 3_600), isAllDay: false, title: "W",
                location: "", details: "", organizerEmail: nil, organizerIsSelf: true, attendees: "[]",
                attendeesOmitted: false, guestsHidden: false, selfResponse: nil, colorId: nil, colorHex: "#000000",
                textHex: nil, eventType: nil, recurringEventId: "s", hangoutLink: nil, entryPoints: "[]",
                htmlLink: nil, busyOnly: false)
        }
        let pending = CalendarPanelPendingDelete(record: record("b", day: 7), scope: .thisAndFollowing)
        XCTAssertFalse(pending.hides(record("a", day: 0)), "before it: kept")
        XCTAssertTrue(pending.hides(record("b", day: 7)))
        XCTAssertTrue(pending.hides(record("c", day: 14)), "after it: hidden")
    }

    // MARK: - The series' first event

    func testTheFirstEventDoesNotOfferThisAndFollowing() async throws {
        let h = try await harness()
        let first = try cached(h, "f_20261201")
        let later = try cached(h, SplitFixture.instanceId)
        let offeredFirst = await h.integration.panelFollowingOffer(first, offline: false)
        let offeredLater = await h.integration.panelFollowingOffer(later, offline: false)
        XCTAssertFalse(offeredFirst.offered, "as Google Calendar: only from the second event")
        XCTAssertEqual(offeredLater, CalendarFollowingOffer(offered: true, changedAfter: 0))
        h.state.leftover = true
        let warned = await h.integration.panelFollowingOffer(later, offline: false)
        XCTAssertEqual(warned.changedAfter, 1, "the event moved on 22 December: the dialog warns (DEC-126)")
        let offline = await h.integration.panelFollowingOffer(later, offline: true)
        XCTAssertEqual(offline, CalendarFollowingOffer(offered: true), "offered, count unknown")
        h.state.leftover = false
        var d = CalendarEventDraft(first, zone: utc)
        d.title = "Renamed"
        let before = h.net.requests.count
        let result = await update(h, first, d)
        XCTAssertEqual(result, .refused(CalendarIntegration.firstOccurrenceMessage))
        XCTAssertTrue(writes(h, from: before).isEmpty, "refused before any write")
    }

    func testNoAnswerForThisAndFollowing() async throws {
        let h = try await harness()
        let instance = try cached(h, SplitFixture.instanceId)
        let result = await h.integration.panelRespond(instance, response: .accepted, scope: .thisAndFollowing,
                                                      offline: false, window: window, zone: utc)
        XCTAssertFalse(result.saved)
        XCTAssertTrue(writes(h).isEmpty)
    }

    // MARK: - The new series' body (pure)

    func testTheNewSeriesBodyKeepsTheInstanceAndAddsTheChanges() throws {
        let instance = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(SplitFixture.instance.utf8)) as? [String: Any])
        var old = CalendarEventDraft(accountId: account, calendarId: account,
                                     start: SplitFixture.start.addingTimeInterval(12 * 3_600),
                                     end: SplitFixture.start.addingTimeInterval(13 * 3_600), timeZone: "Europe/Rome")
        old.title = "Weekly"
        old.guests = ["g1@example.com"]
        var new = old
        new.guests = ["g2@example.com"]
        new.isAllDay = true
        new.start = SplitFixture.start
        new.end = SplitFixture.start.addingTimeInterval(86_400)
        let made = CalendarEventBody.following(instance, from: old, to: new, recurrence: ["RRULE:FREQ=DAILY"],
                                               id: "abc", displayZone: utc, requestId: "r")
        XCTAssertEqual(made.body["id"] as? String, "abc")
        XCTAssertEqual(made.body["summary"] as? String, "Weekly")
        XCTAssertEqual((made.body["start"] as? [String: Any])?["date"] as? String, "2026-12-01", "all-day now")
        XCTAssertEqual((made.body["attendees"] as? [[String: Any]])?.compactMap { $0["email"] as? String },
                       ["a@example.com", "g2@example.com"], "g1 removed, g2 added, the user kept")
        XCTAssertTrue(made.conference)
    }
}
