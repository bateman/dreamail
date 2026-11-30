import XCTest

/// Option B of step 4A: availability next to an invitation, finding its
/// event, where the answer goes, and "add to calendar". The review's
/// security findings (S1–S3) are covered by name.
final class CalendarInvitePlanTests: XCTestCase {

    private func at(_ s: String) -> Date { CalendarClient.parseDateTime(s)! }

    private let meeting = CalendarSpan(start: Date(timeIntervalSince1970: 1_767_607_200), // 2026-01-05T10:00Z
                                       end: Date(timeIntervalSince1970: 1_767_610_800), isAllDay: false)

    private func facts(single: Bool = false, recurring: Bool = false, allDay: Bool = false,
                       organizer: String = "org@y.com") -> CalendarInviteFacts {
        CalendarInviteFacts(
            uid: "uid-1@google.com", summary: "Review", location: "Room 2", organizerEmail: organizer,
            span: allDay
                ? CalendarSpan(start: at("2026-01-04T23:00:00Z"), end: at("2026-01-05T23:00:00Z"), isAllDay: true)
                : meeting,
            isSingleOccurrence: single, isRecurring: recurring)
    }

    /// As `locate` records Google's event: its organizer and its time.
    /// `span` defaults to the invitation's own time; `withoutTime` gives a
    /// record whose time Google did not give (nil span).
    private func located(_ calendarId: String = "primary", organizer: String? = "Org@y.com",
                         span: CalendarSpan? = nil, withoutTime: Bool = false,
                         uid: String = "uid-1@google.com", copy: Bool = false,
                         organizerIsSelf: Bool = false, summary: String = "Review",
                         location: String = "Room 2") -> CalendarInviteEventRecord {
        CalendarInviteEventRecord(messageId: "a@x.com:m1", accountId: "a@x.com", calendarId: calendarId,
                                  eventId: "ev1", iCalUID: uid, organizerEmail: organizer,
                                  span: withoutTime ? nil : (span ?? meeting), isImportedCopy: copy,
                                  organizerIsSelf: organizerIsSelf, summary: summary,
                                  location: location, checkedAt: Date())
    }

    private func source(_ id: String, primary: Bool = false, role: String = "owner") -> CalendarSourceRecord {
        CalendarSourceRecord(accountId: "a@x.com", entry: GCalendarListEntry(
            id: id, summary: nil, timeZone: "UTC", primary: primary, accessRole: role))
    }

    private func service(_ net: CalendarStubTransport,
                         scopes: [String] = CalendarScope.recommended) -> CalendarInviteService {
        let grant = CalendarGrant(scopes: Set(scopes))
        let tokens = CalendarTokenSource(accountId: "a@x.com", enabled: true,
                                         readRefreshToken: CalendarStubKeychain().reader,
                                         refresh: { _ in ("t", 3600) })
        return CalendarInviteService(client: CalendarClient(grant: grant, tokens: tokens,
                                                            transport: net.transport),
                                     grant: grant)
    }

    private func path(_ r: URLRequest) -> String { r.url?.path ?? "" }

    private static let selfAttendee =
        #"{"etag":"\"e1\"","attendees":[{"email":"a@x.com","self":true,"responseStatus":"needsAction"}]}"#

    // MARK: - Where the answer goes

    /// One channel per answer (C-40 fix): the calendar when Google's event
    /// is the invitation's and may be written, the e-mail in every other case.
    func testTheCalendarAnswersOnlyForTheSameWritableEventAndTheEmailOtherwise() {
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: located(), canWrite: true),
                       .calendar(calendarId: "primary", eventId: "ev1"),
                       "in Google Calendar and writable: the calendar answers, no e-mail")
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: nil, canWrite: true), .emailOnly,
                       "not in Google Calendar")
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: located(), canWrite: false), .emailOnly,
                       "read-only grant")
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: nil, canWrite: false), .emailOnly,
                       "not connected: nothing located, nothing writable")
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(single: true), event: located(), canWrite: true),
                       .emailOnly, "one occurrence of a series keeps the e-mail reply only")
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(recurring: true), event: located(), canWrite: true),
                       .calendar(calendarId: "primary", eventId: "ev1"), "a whole series answers on its master")
        var cancelled = facts()
        cancelled.isAnswerable = false
        XCTAssertEqual(CalendarRSVPRoute.route(for: cancelled, event: located(), canWrite: true),
                       .notAnswerable, "what #51 refuses to answer stays unanswered")
    }

    /// Review R1: on a shared calendar Google's `self` is that calendar's
    /// owner; writing there would answer for them. Only the primary answers.
    func testOnlyThePrimaryCalendarAnswers() {
        for other in ["work@x.com", "boss@y.com", "team@group.calendar.google.com"] {
            XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: located(other), canWrite: true),
                           .emailOnly, other)
        }
    }

    func testCopiesTheUsersOwnEventsAndOtherTitlesAnswerByEmail() {
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: located(copy: true), canWrite: true),
                       .emailOnly, "a copy: Google would notify nobody")
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: located(organizerIsSelf: true),
                                               canWrite: true),
                       .emailOnly, "the user's own event: a patch would mail every guest")
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: located(summary: "Board vote"),
                                               canWrite: true),
                       .emailOnly, "the card shows another title than Google's")
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: located(location: "Elsewhere"),
                                               canWrite: true), .emailOnly)
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: located(summary: " Review\n"),
                                               canWrite: true),
                       .calendar(calendarId: "primary", eventId: "ev1"), "spaces around do not count")
    }

    func testCreatorSelfOrPrivateCopyMarksACopy() throws {
        func event(_ extra: String) throws -> GCalendarEvent {
            try JSONDecoder().decode(GCalendarEvent.self, from: Data(#"{"id":"e"\#(extra)}"#.utf8))
        }
        XCTAssertTrue(try event(#","creator":{"email":"a@x.com","self":true}"#).isImportedCopy,
                      "an import made before the mark existed")
        XCTAssertTrue(try event(#","privateCopy":true"#).isImportedCopy)
        XCTAssertFalse(try event(#","creator":{"email":"org@y.com"}"#).isImportedCopy)
        let own = try event(#","organizer":{"email":"a@x.com","self":true}"#)
        XCTAssertTrue(CalendarInviteEventRecord(messageId: "m", accountId: "a@x.com", calendarId: "primary",
                                                event: own, iCalUID: "u", calendarTimeZone: "UTC",
                                                fallback: TimeZone(identifier: "UTC")!,
                                                checkedAt: Date()).organizerIsSelf)
    }

    func testADisabledCalendarAPIIsNotOneCalendarsProblem() {
        XCTAssertFalse(CalendarInviteService.isPerCalendar(.http(403, reason: "accessNotConfigured")))
        XCTAssertFalse(CalendarInviteService.isPerCalendar(.http(403, reason: "SERVICE_DISABLED")))
        XCTAssertTrue(CalendarInviteService.isPerCalendar(.http(403, reason: "forbidden")))
        XCTAssertTrue(CalendarInviteService.isPerCalendar(.http(404, reason: nil)))
    }

    /// Exactly one of calendar and e-mail answers: the e-mail is needed
    /// unless the calendar was written, and never for an unanswerable one.
    func testTheEmailIsNeededExactlyWhenTheCalendarDidNotAnswer() {
        let onCalendar = CalendarRSVPRoute.calendar(calendarId: "p", eventId: "e")
        func outcome(_ route: CalendarRSVPRoute, written: Bool) -> CalendarRSVPOutcome {
            CalendarRSVPOutcome(route: route, calendarWritten: written, eventGone: false, calendarError: nil)
        }
        XCTAssertFalse(outcome(onCalendar, written: true).needsEmail, "written: no e-mail")
        XCTAssertTrue(outcome(onCalendar, written: false).needsEmail, "write failed: fall back")
        XCTAssertTrue(outcome(.emailOnly, written: false).needsEmail)
    }

    /// S1 variant A: a forged REQUEST reuses the UID of a real event on the
    /// user's calendar, with another time (or another organizer). Answering
    /// it must not touch the real event.
    func testAForgedInviteWithARealUIDDoesNotWriteOnTheRealEvent() {
        let real = located(span: CalendarSpan(start: at("2026-01-07T15:00:00Z"),
                                              end: at("2026-01-07T16:00:00Z"), isAllDay: false))
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: real, canWrite: true), .emailOnly,
                       "another time: e-mail only (to the forged organizer, as #51 shows on the card)")
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(organizer: "attacker@evil.example"),
                                               event: located(), canWrite: true), .emailOnly,
                       "another organizer: e-mail only")
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: located(organizer: nil), canWrite: true),
                       .emailOnly, "Google gave no organizer: no match")
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: located(withoutTime: true), canWrite: true),
                       .emailOnly)
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: located(uid: "other"), canWrite: true),
                       .emailOnly)
        var noTime = facts()
        noTime.span = nil
        XCTAssertEqual(CalendarRSVPRoute.route(for: noTime, event: located(), canWrite: true), .emailOnly)
    }

    /// S1 variant B: the forged invite is answered through the service; the
    /// real event receives no PATCH at all.
    func testAForgedInviteSendsNothingToCalendar() async {
        let net = CalendarStubTransport()
        let real = located(span: CalendarSpan(start: at("2026-01-07T15:00:00Z"),
                                              end: at("2026-01-07T16:00:00Z"), isAllDay: false))
        let outcome = await service(net).respond(.declined, facts: facts(), event: real)
        XCTAssertEqual(outcome.route, .emailOnly)
        XCTAssertFalse(outcome.calendarWritten)
        XCTAssertEqual(net.requests.count, 0)
    }

    func testMatchingIgnoresCaseAndSubSecondDifferences() {
        let close = CalendarSpan(start: meeting.start.addingTimeInterval(0.4),
                                 end: meeting.end.addingTimeInterval(-0.4), isAllDay: false)
        XCTAssertTrue(CalendarRSVPRoute.matches(facts(organizer: "ORG@Y.COM"), located(span: close)))
        let off = CalendarSpan(start: meeting.start.addingTimeInterval(60), end: meeting.end, isAllDay: false)
        XCTAssertFalse(CalendarRSVPRoute.matches(facts(), located(span: off)))
    }

    func testRespondWritesTheAnswerAndLetsGoogleNotify() async {
        let net = CalendarStubTransport()
        net.respond = { request, _ in
            request.httpMethod == "GET" ? (200, Self.selfAttendee, [:]) : (200, "{}", [:])
        }
        let outcome = await service(net).respond(.declined, facts: facts(), event: located())
        XCTAssertEqual(outcome, CalendarRSVPOutcome(
            route: .calendar(calendarId: "primary", eventId: "ev1"),
            calendarWritten: true, eventGone: false, calendarError: nil))
        XCTAssertEqual(net.requests.map(\.httpMethod), ["GET", "PATCH"])
        XCTAssertEqual(path(net.requests[1]), "/calendar/v3/calendars/primary/events/ev1")
        XCTAssertEqual(net.requests[1].url?.query, "sendUpdates=all")
        XCTAssertEqual(net.requests[1].value(forHTTPHeaderField: "If-Match"), #""e1""#)
    }

    /// A failed calendar write leaves the e-mail to answer instead.
    func testAFailedCalendarWriteLeavesTheEmailToSend() async {
        for (status, body, gone) in [(404, "{}", true), (500, "{}", false), (403, "{}", false)] {
            let net = CalendarStubTransport()
            net.respond = { request, _ in
                request.httpMethod == "GET" ? (200, Self.selfAttendee, [:]) : (status, body, [:])
            }
            let outcome = await service(net).respond(.accepted, facts: facts(), event: located())
            XCTAssertTrue(outcome.needsEmail, "\(status)")
            XCTAssertFalse(outcome.calendarWritten, "\(status)")
            XCTAssertEqual(outcome.eventGone, gone, "\(status): forget the event only when it is gone")
            XCTAssertNotNil(outcome.calendarError)
        }
    }

    func testNotAGuestMeansEmailOnly() async {
        let net = CalendarStubTransport()
        net.respond = { _, _ in (200, #"{"attendees":[{"email":"org@y.com"}]}"#, [:]) }
        let outcome = await service(net).respond(.accepted, facts: facts(), event: located())
        XCTAssertTrue(outcome.needsEmail)
        XCTAssertFalse(outcome.calendarWritten)
        XCTAssertEqual(outcome.calendarError, .notAnAttendee)
        XCTAssertEqual(net.requests.map(\.httpMethod), ["GET"], "no PATCH")
    }

    func testEmailOnlyRouteSendsNothingToCalendar() async {
        let net = CalendarStubTransport()
        let outcome = await service(net).respond(.accepted, facts: facts(), event: nil)
        XCTAssertEqual(outcome.route, .emailOnly)
        XCTAssertTrue(outcome.needsEmail)
        XCTAssertEqual(net.requests.count, 0)
    }

    // MARK: - Finding the invitation's event

    func testLocateLooksInPrimaryThenTheOtherChosenCalendarsAndKeepsGooglesData() async throws {
        let net = CalendarStubTransport()
        net.respond = { request, _ in
            request.url?.path.contains("/calendars/team@group/") == true
                ? (200, #"{"items":[{"id":"inst_1","recurringEventId":"series"},{"id":"series","organizer":{"email":"org@y.com"},"start":{"dateTime":"2026-01-05T10:00:00Z"},"end":{"dateTime":"2026-01-05T11:00:00Z"}}]}"#, [:])
                : (200, #"{"items":[{"id":"old","status":"cancelled"}]}"#, [:])
        }
        let record = try await service(net).locate(
            facts(), chosen: [source("a@x.com", primary: true), source("team@group"),
                              source("boss@y.com", role: "freeBusyReader")],
            messageId: "a@x.com:m1", accountId: "a@x.com")
        XCTAssertEqual(net.requests.map(path), ["/calendar/v3/calendars/primary/events",
                                                "/calendar/v3/calendars/team@group/events"])
        XCTAssertEqual(URLComponents(url: net.requests[0].url!, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "iCalUID" }?.value, "uid-1@google.com")
        let found = try XCTUnwrap(record)
        XCTAssertEqual(found.calendarId, "team@group")
        XCTAssertEqual(found.eventId, "series", "a series is answered on its master event")
        XCTAssertEqual(found.organizerEmail, "org@y.com")
        XCTAssertEqual(found.span, meeting)
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: found, canWrite: true), .emailOnly,
                       "found only on another calendar: its `self` is not the user, so e-mail")
    }

    func testLocateSkipsACalendarItCannotReadAndReturnsNilWhenAbsent() async throws {
        let net = CalendarStubTransport()
        net.respond = { request, _ in
            request.url?.path.contains("/primary/") == true
                ? (404, #"{"error":{"errors":[{"reason":"notFound"}]}}"#, [:])
                : (200, #"{"items":[]}"#, [:])
        }
        let record = try await service(net).locate(facts(), chosen: [source("team@group")],
                                                   messageId: "m", accountId: "a@x.com")
        XCTAssertNil(record)
        XCTAssertEqual(net.requests.count, 2)
    }

    // MARK: - Availability

    func testAvailabilityReadsChosenCalendarsAndUsesFreeBusyForTheOthers() async throws {
        let net = CalendarStubTransport()
        net.respond = { request, _ in
            if request.url?.path == "/calendar/v3/freeBusy" {
                return (200, #"{"calendars":{"boss@y.com":{"busy":[{"start":"2026-01-05T10:30:00Z","end":"2026-01-05T12:00:00Z"}]}}}"#, [:])
            }
            return (200, #"{"timeZone":"UTC","items":[{"id":"own","iCalUID":"uid-1@google.com","start":{"dateTime":"2026-01-05T10:00:00Z"},"end":{"dateTime":"2026-01-05T11:00:00Z"}},{"id":"clash","summary":"1:1","start":{"dateTime":"2026-01-05T09:30:00Z"},"end":{"dateTime":"2026-01-05T10:15:00Z"}}]}"#, [:])
        }
        let result = try await service(net).availability(
            for: facts(), chosen: [source("a@x.com", primary: true), source("boss@y.com", role: "freeBusyReader")],
            zone: TimeZone(identifier: "UTC")!)
        let found = try XCTUnwrap(result)
        XCTAssertEqual(found.conflicts.map(\.source), [
            .event(calendarId: "a@x.com", eventId: "clash", summary: "1:1"),
            .freeBusy(calendarId: "boss@y.com"),
        ], "the invitation's own event is not a conflict")
        XCTAssertTrue(found.isIncomplete, "free/busy cannot tell the invitation apart")
        let list = try XCTUnwrap(net.requests.first)
        let q = URLComponents(url: list.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(q.first { $0.name == "timeMin" }?.value, "2026-01-05T00:00:00Z")
        XCTAssertEqual(q.first { $0.name == "timeMax" }?.value, "2026-01-06T00:00:00Z")
    }

    /// R6: with only free/busy access, the invitation already on the primary
    /// calendar does not conflict with itself.
    func testFreeBusyOnlyGrantDoesNotMakeTheInviteConflictWithItself() async throws {
        let net = CalendarStubTransport()
        net.respond = { _, _ in
            (200, #"{"calendars":{"a@x.com":{"busy":[{"start":"2026-01-05T10:00:00Z","end":"2026-01-05T11:00:00Z"}]}}}"#, [:])
        }
        let result = try await service(net, scopes: [CalendarScope.eventsFreeBusy]).availability(
            for: facts(), chosen: [source("a@x.com", primary: true)], zone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(result?.conflicts, [])
        XCTAssertEqual(result?.isIncomplete, true)
        XCTAssertEqual(net.requests.map(path), ["/calendar/v3/freeBusy"])
    }

    func testAvailabilityWithAFailingCalendarIsIncompleteNotAnError() async throws {
        let net = CalendarStubTransport()
        net.respond = { _, _ in (403, #"{"error":{"errors":[{"reason":"forbidden"}]}}"#, [:]) }
        let result = try await service(net).availability(for: facts(), chosen: [source("team@group")])
        XCTAssertEqual(result?.isIncomplete, true)
        XCTAssertEqual(result?.isFree, true)
    }

    func testNoAvailabilityWithoutATimeOrACalendar() async throws {
        let net = CalendarStubTransport()
        var noTime = facts()
        noTime.span = nil
        let s = service(net)
        let a = try await s.availability(for: noTime, chosen: [source("p", primary: true)])
        let b = try await s.availability(for: facts(), chosen: [])
        XCTAssertNil(a)
        XCTAssertNil(b)
        XCTAssertEqual(net.requests.count, 0)
    }

    // MARK: - Add to calendar

    func testImportBodyKeepsTheUIDAndTimesAndListsTheUserAsGuest() throws {
        let rome = TimeZone(identifier: "Europe/Rome")!
        let timed = try XCTUnwrap(CalendarInvitePlan.importBody(facts(), ownerEmail: "a@x.com", zone: rome))
        XCTAssertEqual(timed["iCalUID"] as? String, "uid-1@google.com")
        XCTAssertEqual(timed["summary"] as? String, "Review")
        XCTAssertEqual(timed["location"] as? String, "Room 2")
        XCTAssertEqual((timed["organizer"] as? [String: String])?["email"], "org@y.com")
        XCTAssertEqual((timed["start"] as? [String: String])?["dateTime"], "2026-01-05T10:00:00Z")
        XCTAssertEqual((timed["end"] as? [String: String])?["dateTime"], "2026-01-05T11:00:00Z")
        XCTAssertEqual(timed["attendees"] as? [[String: String]],
                       [["email": "a@x.com", "responseStatus": "needsAction"]])
        XCTAssertEqual((timed["extendedProperties"] as? [String: [String: String]])?["private"],
                       [CalendarInvitePlan.importedMarker: "1"], "the copy is marked as DreaMail's")

        let allDay = try XCTUnwrap(CalendarInvitePlan.importBody(facts(allDay: true), ownerEmail: "a@x.com",
                                                                 zone: rome))
        XCTAssertEqual((allDay["start"] as? [String: String])?["date"], "2026-01-05")
        XCTAssertEqual((allDay["end"] as? [String: String])?["date"], "2026-01-06")

        var noTime = facts()
        noTime.span = nil
        XCTAssertNil(CalendarInvitePlan.importBody(noTime, ownerEmail: "a@x.com", zone: rome))
        XCTAssertNil(CalendarInvitePlan.importBody(facts(), ownerEmail: "", zone: rome))
    }

    /// Imported after an e-mail answer, the guest carries that answer, so
    /// Google Calendar shows it at once.
    func testImportBodyCarriesTheAnswer() throws {
        let utc = TimeZone(identifier: "UTC")!
        for response in [CalendarResponse.accepted, .tentative, .declined] {
            let body = try XCTUnwrap(CalendarInvitePlan.importBody(facts(), ownerEmail: "a@x.com",
                                                                   response: response, zone: utc))
            XCTAssertEqual(body["attendees"] as? [[String: String]],
                           [["email": "a@x.com", "responseStatus": response.rawValue]])
        }
    }

    /// As Gmail: Yes and Maybe add the invitation; No does not (DEC-102).
    func testOnlyYesAndMaybeAddTheInvitation() {
        XCTAssertTrue(CalendarInvitePlan.importsWithAnswer(.accepted))
        XCTAssertTrue(CalendarInvitePlan.importsWithAnswer(.tentative))
        XCTAssertFalse(CalendarInvitePlan.importsWithAnswer(.declined))
    }

    func testTheRefusedGuestHasAClearMessage() {
        let body = Data(#"{"error":{"errors":[{"reason":"participantIsNeitherOrganizerNorAttendee"}]}}"#.utf8)
        let error = CalendarError.classify(status: 400, body: body, retryAfterHeader: nil)
        XCTAssertEqual(error, .http(400, reason: "participantIsNeitherOrganizerNorAttendee"))
        XCTAssertEqual(error.errorDescription,
                       "Google Calendar did not accept this account as a guest of the event.")
    }

    func testAddToCalendarIsOfferedOnlyWhenItMakesSense() {
        XCTAssertTrue(CalendarInvitePlan.canAddToCalendar(facts(), event: nil, canWrite: true))
        XCTAssertFalse(CalendarInvitePlan.canAddToCalendar(facts(), event: located(), canWrite: true))
        XCTAssertFalse(CalendarInvitePlan.canAddToCalendar(facts(), event: nil, canWrite: false))
        XCTAssertFalse(CalendarInvitePlan.canAddToCalendar(facts(single: true), event: nil, canWrite: true))
        XCTAssertFalse(CalendarInvitePlan.canAddToCalendar(facts(recurring: true), event: nil, canWrite: true),
                       "R4: a series would be imported as one event")
        var noTime = facts()
        noTime.span = nil
        XCTAssertFalse(CalendarInvitePlan.canAddToCalendar(noTime, event: nil, canWrite: true))
        var cancelled = facts()
        cancelled.isAnswerable = false
        XCTAssertFalse(CalendarInvitePlan.canAddToCalendar(cancelled, event: nil, canWrite: true))
        var longUID = facts()
        longUID.uid = String(repeating: "u", count: CalendarClient.maxUIDBytes + 1)
        XCTAssertFalse(CalendarInvitePlan.canAddToCalendar(longUID, event: nil, canWrite: true))
    }

    /// After "Add to calendar" the event is DreaMail's private copy: Google
    /// would notify nobody, so the answer goes by e-mail, never zero answers.
    func testAfterAddToCalendarTheAnswerGoesByEmail() async throws {
        let net = CalendarStubTransport()
        net.respond = { request, _ in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("POST", "/calendar/v3/calendars/primary/events/import"):
                return (200, #"{"id":"new1","iCalUID":"uid-1@google.com","organizer":{"email":"org@y.com"},"start":{"dateTime":"2026-01-05T10:00:00Z"},"end":{"dateTime":"2026-01-05T11:00:00Z"},"attendees":[{"email":"a@x.com","self":true,"responseStatus":"needsAction"}],"extendedProperties":{"private":{"dreamailImported":"1"}}}"#, [:])
            case ("GET", _):
                return (200, Self.selfAttendee, [:])
            default:
                return (200, "{}", [:])
            }
        }
        let s = service(net)
        let record = try await s.addToCalendar(facts(),
                                               messageId: "a@x.com:m1", accountId: "a@x.com")
        XCTAssertEqual(record.eventId, "new1")
        XCTAssertEqual(record.calendarId, "primary")
        XCTAssertTrue(record.isImportedCopy)
        let imported = try XCTUnwrap(JSONSerialization.jsonObject(with: net.requests[0].httpBody ?? Data())
                                     as? [String: Any])
        XCTAssertEqual((imported["attendees"] as? [[String: String]])?.first?["email"], "a@x.com")

        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: record, canWrite: true), .emailOnly)
        let outcome = await s.respond(.accepted, facts: facts(), event: record)
        XCTAssertFalse(outcome.calendarWritten)
        XCTAssertTrue(outcome.needsEmail)
        XCTAssertEqual(net.requests.map(\.httpMethod), ["POST"], "no PATCH on the copy")
    }

    /// The copy is recognised from Google's event as `locate` reads it later.
    func testAnImportedCopyFoundLaterStillAnswersByEmail() throws {
        let json = #"{"id":"c1","iCalUID":"uid-1@google.com","summary":"Review","location":"Room 2","organizer":{"email":"org@y.com"},"start":{"dateTime":"2026-01-05T10:00:00Z"},"end":{"dateTime":"2026-01-05T11:00:00Z"},"extendedProperties":{"private":{"dreamailImported":"1"}}}"#
        let event = try JSONDecoder().decode(GCalendarEvent.self, from: Data(json.utf8))
        XCTAssertTrue(event.isImportedCopy)
        let record = CalendarInviteEventRecord(messageId: "m", accountId: "a@x.com", calendarId: "primary",
                                               event: event, iCalUID: "uid-1@google.com",
                                               calendarTimeZone: "UTC", fallback: TimeZone(identifier: "UTC")!, checkedAt: Date())
        XCTAssertTrue(CalendarRSVPRoute.matches(facts(), record), "same event in every other way")
        XCTAssertEqual(CalendarRSVPRoute.route(for: facts(), event: record, canWrite: true), .emailOnly)

        let other = #"{"id":"c2","extendedProperties":{"private":{"something":"else"}}}"#
        XCTAssertFalse(try JSONDecoder().decode(GCalendarEvent.self, from: Data(other.utf8)).isImportedCopy)
    }

    func testAddToCalendarNeedsTheWriteScope() async {
        let net = CalendarStubTransport()
        do {
            _ = try await service(net, scopes: [CalendarScope.eventsFreeBusy])
                .addToCalendar(facts(), messageId: "m", accountId: "a@x.com")
            XCTFail("needs calendar.events")
        } catch {
            XCTAssertEqual(error as? CalendarError, .notGranted(.writeEvents))
        }
        XCTAssertEqual(net.requests.count, 0)
    }
}
