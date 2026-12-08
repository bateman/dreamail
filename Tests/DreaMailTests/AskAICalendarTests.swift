import XCTest

/// Requests the demo transport saw, for counting writes.
private final class SeenRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    func add(_ request: URLRequest) {
        lock.withLock { all.append("\(request.httpMethod ?? "GET") \(request.url?.path ?? "")") }
    }
    var posts: [String] { lock.withLock { all.filter { $0.hasPrefix("POST") && !$0.hasSuffix("/freeBusy") } } }
}

/// Ask AI's Calendar tools (DEC-171): offered only when allowed, arguments
/// checked, and nothing written without the user's yes.
@MainActor
final class AskAICalendarTests: XCTestCase {
    private let rome = TimeZone(identifier: "Europe/Rome")!

    private func calendar(_ account: String, _ id: String, _ name: String, primary: Bool = false,
                          role: String = "owner", zone: String? = "Europe/Rome") -> CalendarPanelCalendarRecord {
        CalendarPanelCalendarRecord(accountId: account, calendarId: id, name: name, colorHex: "#000000",
                                    textHex: nil, accessRole: role, timeZone: zone, isPrimary: primary,
                                    googleSelected: true, userShown: nil, position: 0, refreshedAt: nil)
    }

    private var writable: [CalendarPanelCalendarRecord] {
        [calendar("a@example.com", "a@example.com", "Me", primary: true),
         calendar("a@example.com", "uniba@example.com", "Uniba"),
         calendar("b@example.com", "b@example.com", "Bea", primary: true),
         calendar("b@example.com", "team@example.com", "Team"),
         calendar("a@example.com", "team-a@example.com", "Team")]
    }

    private func draft(_ json: String, preferred: String? = nil) throws -> CalendarEventDraft {
        try AskAICalendar.draft(argumentsJSON: json, writable: writable, preferredAccount: preferred,
                                accountOrder: ["a@example.com", "b@example.com"], displayZone: rome)
    }

    private func message(_ json: String) -> String {
        do { _ = try draft(json); return "" } catch { return error.localizedDescription }
    }

    // MARK: Offering

    func testToolsFollowTheSwitchAndTheGrant() {
        let write = CalendarGrant(scopes: [CalendarScope.events, CalendarScope.eventsFreeBusy])
        let readOnly = CalendarGrant(scopes: [CalendarScope.eventsFreeBusy])
        let names = { (access: AskAICalendar.Access) in Set(AskAITools.llmToolSpecs(calendar: access).map(\.name)) }

        let off = AskAICalendar.access(switchOn: false, statuses: [.connected(write)])
        XCTAssertFalse(names(off).contains(AskAICalendar.createToolName))
        XCTAssertTrue(off.note.contains("does not include Google Calendar"))

        let none = AskAICalendar.access(switchOn: true, statuses: [.notConnected])
        XCTAssertFalse(names(none).contains(AskAICalendar.createToolName))
        XCTAssertFalse(names(none).contains(AskAICalendar.availabilityToolName))
        XCTAssertTrue(none.note.contains("Connect Google Calendar"), none.note)

        let reads = AskAICalendar.access(switchOn: true, statuses: [.connected(readOnly)])
        XCTAssertFalse(names(reads).contains(AskAICalendar.createToolName))
        XCTAssertTrue(names(reads).contains(AskAICalendar.availabilityToolName))
        XCTAssertTrue(reads.note.contains("Creating events is not available"))

        let both = AskAICalendar.access(switchOn: true, statuses: [.notConnected, .connected(write)])
        XCTAssertTrue(names(both).isSuperset(of: [AskAICalendar.createToolName, AskAICalendar.availabilityToolName]))
        XCTAssertTrue(AskAITools.requiresExplicitClick(AskAICalendar.createToolName))
        XCTAssertFalse(AskAITools.isWriteTool(AskAICalendar.availabilityToolName))
        // Ask AI-only: an external MCP client never sees them.
        let catalog = Set(MCPTools.catalog.map(\.name))
        XCTAssertFalse(catalog.contains(AskAICalendar.createToolName))
        XCTAssertFalse(catalog.contains(AskAICalendar.availabilityToolName))
    }

    func testCreateSchemaRequiresTitleAndStart() throws {
        let spec = try XCTUnwrap(AskAITools.llmToolSpecs(calendar: .init(canCreate: true, note: ""))
            .first { $0.name == AskAICalendar.createToolName })
        let object = try JSONSerialization.jsonObject(with: Data(spec.inputSchemaJSON.utf8)) as? [String: Any]
        XCTAssertEqual(object?["required"] as? [String], ["title", "start"])
        let properties = try XCTUnwrap(object?["properties"] as? [String: Any])
        for key in ["end", "all_day", "time_zone", "calendar", "account", "location", "description", "guests"] {
            XCTAssertNotNil(properties[key], key)
        }
    }

    // MARK: Arguments

    func testTimedEvent() throws {
        let d = try draft(#"{"title":"Esame","start":"2026-12-10T10:00","calendar":"uniba","location":"Aula 3"}"#)
        XCTAssertEqual(d.calendarId, "uniba@example.com")
        XCTAssertEqual(d.timeZone, "Europe/Rome")
        XCTAssertEqual(d.start, ISO8601DateFormatter().date(from: "2026-12-10T09:00:00Z"))
        XCTAssertEqual(d.end.timeIntervalSince(d.start), 3_600, "an hour by default")
        XCTAssertEqual(d.location, "Aula 3")
        XCTAssertFalse(d.isAllDay)
    }

    func testAllDayEndIsTheDayAfterTheLastDay() throws {
        let d = try draft(#"{"title":"Trip","start":"2026-12-10","end":"2026-12-12","all_day":true}"#)
        XCTAssertTrue(d.isAllDay)
        XCTAssertEqual(d.calendarId, "a@example.com", "the primary calendar by default")
        XCTAssertEqual(d.end.timeIntervalSince(d.start), 3 * 86_400)
        XCTAssertEqual(AskAICalendar.when(d, displayZone: rome), "Thu 10 Dec 2026 – Sat 12 Dec 2026, all day")
    }

    func testDefaultCalendarFollowsTheOpenThreadsAccount() throws {
        XCTAssertEqual(try draft(#"{"title":"x","start":"2026-12-10T10:00"}"#, preferred: "b@example.com").calendarId,
                       "b@example.com")
    }

    func testBadArgumentsAreRefusedWithAReason() {
        XCTAssertEqual(message(#"{"start":"2026-12-10T10:00"}"#), "title is required")
        XCTAssertEqual(message(#"{"title":"x","start":"tomorrow"}"#), "start must be YYYY-MM-DDTHH:MM")
        XCTAssertEqual(message(#"{"title":"x","start":"2026-12-10T10:00","end":"2026-12-10T09:00"}"#),
                       "The event must end after it starts.")
        XCTAssertTrue(message(#"{"title":"x","start":"2026-12-10T10:00","time_zone":"Mars/Base"}"#)
            .contains("not an IANA time zone"))
        XCTAssertTrue(message(#"{"title":"x","start":"2026-12-10T10:00","guests":["not an address"]}"#)
            .contains("is not an email address"))
        XCTAssertTrue(message(#"{"title":"x","start":"2026-12-10T10:00","calendar":"Holidays"}"#)
            .contains("Calendars you can add events to: Me (a@example.com)"))
        XCTAssertTrue(message(#"{"title":"x","start":"2026-12-10T10:00","calendar":"Team"}"#)
            .contains("Several calendars match"))
        XCTAssertTrue(message("[1]").contains("JSON object"))
    }

    func testAccountNarrowsAnAmbiguousName() throws {
        let d = try draft(#"{"title":"x","start":"2026-12-10T10:00","calendar":"Team","account":"B@example.com"}"#)
        XCTAssertEqual(d.calendarId, "team@example.com")
    }

    func testCardNamesTheEventAndWarnsAboutGuests() throws {
        let d = try draft(#"{"title":"Esame","start":"2026-12-10T10:00","end":"2026-12-10T12:30","calendar":"Uniba","guests":["g@example.com"],"description":"Bring ID"}"#)
        let card = AskAICalendar.confirmContent(d, calendarName: "Uniba", displayZone: rome)
        XCTAssertEqual(card.summary, "Add “Esame” to the calendar Uniba (a@example.com), "
            + "Thu 10 Dec 2026, 10:00–12:30 (Europe/Rome). Google emails an invitation to 1 guest: g@example.com.")
        XCTAssertEqual(card.bodyPreview, "Guests: g@example.com\n\nBring ID")
        XCTAssertTrue(card.requiresExplicitClick)
    }

    /// A title or location cannot carry line breaks that push the guests
    /// below what the user reads on the card.
    func testTitleAndLocationAreOneLine() {
        XCTAssertEqual(message(#"{"title":"Esame\n\n\n\nreal","start":"2026-12-10T10:00"}"#),
                       "title must be one line, without control characters")
        XCTAssertEqual(message(#"{"title":"x","start":"2026-12-10T10:00","location":"Aula\u2028\u2028more"}"#),
                       "location must be one line, without control characters")
        XCTAssertEqual(message(#"{"title":"x\u0007","start":"2026-12-10T10:00"}"#),
                       "title must be one line, without control characters")
        let long = String(repeating: "a", count: CalendarPanelStore.maxLine + 1)
        XCTAssertEqual(message(#"{"title":"x","start":"2026-12-10T10:00","location":"\#(long)"}"#),
                       "The location is too long.")
    }

    func testGuestsOffTheThreadAreFlagged() throws {
        let d = try draft(#"{"title":"Esame","start":"2026-12-10T10:00","guests":["Dana@example.com","eve@evil.example"]}"#)
        let card = AskAICalendar.confirmContent(d, calendarName: "Me", displayZone: rome,
                                                threadAddresses: ["dana@example.com", "a@example.com"])
        XCTAssertTrue(card.summary.hasSuffix("Google emails an invitation to 2 guests: Dana@example.com, "
            + "eve@evil.example. Warning: guest not on the thread: eve@evil.example."), card.summary)
        let noThread = AskAICalendar.confirmContent(d, calendarName: "Me", displayZone: rome)
        XCTAssertFalse(noThread.summary.contains("Warning"))
    }

    /// A bare time is the Mac's, not the calendar's (Rome here).
    func testBareTimeIsTheMacsZone() throws {
        let newYork = TimeZone(identifier: "America/New_York")!
        let d = try AskAICalendar.draft(argumentsJSON: #"{"title":"x","start":"2026-12-10T10:00","calendar":"Uniba"}"#,
                                        writable: writable, preferredAccount: nil,
                                        accountOrder: ["a@example.com"], displayZone: newYork)
        XCTAssertEqual(d.timeZone, "America/New_York")
        XCTAssertEqual(d.start, ISO8601DateFormatter().date(from: "2026-12-10T15:00:00Z"))
    }

    func testMonthAcrossADSTChangeFits() throws {
        XCTAssertNoThrow(try AskAICalendar.availabilityRange(
            argumentsJSON: #"{"start":"2026-10-01T00:00","end":"2026-11-01T00:00"}"#, displayZone: rome))
    }

    func testBusyReportNamesMultiDayEndsCapsAndUnreadAccounts() {
        let day = ISO8601DateFormatter().date(from: "2026-12-10T09:00:00Z")!
        let long = DateInterval(start: day, end: day.addingTimeInterval(2 * 86_400))
        let many = (0..<105).map { DateInterval(start: day.addingTimeInterval(Double($0) * 3_600), duration: 1_800) }
        let report = AskAICalendar.busyReport(
            [(calendar("a@example.com", "a@example.com", "Me"), CalendarFreeBusy(calendarId: "a", busy: [long], failed: false)),
             (calendar("a@example.com", "w@example.com", "Work"), CalendarFreeBusy(calendarId: "w", busy: many, failed: false))],
            unread: ["b@example.com"], range: long, zone: rome)
        XCTAssertTrue(report.contains("- Me (a@example.com): busy Thu 10 Dec 10:00–Sat 12 Dec 10:00"), report)
        XCTAssertTrue(report.contains(", …and 5 more"), report)
        XCTAssertTrue(report.hasSuffix("- b@example.com: could not be read"), report)
    }

    func testAvailabilityRangeIsBounded() throws {
        let (range, zone, account) = try AskAICalendar.availabilityRange(
            argumentsJSON: #"{"start":"2026-12-10T08:00","end":"2026-12-10T18:00","account":"a@example.com"}"#,
            displayZone: rome)
        XCTAssertEqual(range.duration, 10 * 3_600)
        XCTAssertEqual(zone, rome)
        XCTAssertEqual(account, "a@example.com")
        XCTAssertThrowsError(try AskAICalendar.availabilityRange(
            argumentsJSON: #"{"start":"2026-12-01T00:00","end":"2027-02-01T00:00"}"#, displayZone: rome))
    }

    // MARK: Confirmation gate, through the real integration

    func testNothingIsWrittenWithoutTheUsersYes() async throws {
        let seen = SeenRequests()
        let integration = CalendarPanelDemo.makeIntegration(zone: rome, observe: { seen.add($0) })
        let accounts = [CalendarPanelDemo.you, CalendarPanelDemo.zoe]
        let args = #"{"title":"Budget review","start":"2026-12-10T10:00","calendar":"Side project"}"#
        var shown: AskAITools.ConfirmContent?

        let declined = await integration.askAICreateEvent(argumentsJSON: args, accountIds: accounts,
                                                          preferredAccount: nil, zone: rome) { card in
            shown = card
            return false
        }
        XCTAssertTrue(declined.isError)
        XCTAssertEqual(declined.text, "The user declined this action.")
        XCTAssertTrue(shown?.summary.contains("“Budget review” to the calendar Side project") == true)
        XCTAssertEqual(seen.posts, [], "no write before the yes")

        let refused = await integration.askAICreateEvent(
            argumentsJSON: #"{"title":"x","start":"2026-12-10T10:00","calendar":"Holidays"}"#,
            accountIds: accounts, preferredAccount: nil, zone: rome) { _ in
            XCTFail("a read-only calendar never reaches the card")
            return true
        }
        XCTAssertTrue(refused.isError)
        XCTAssertEqual(seen.posts, [])

        let added = await integration.askAICreateEvent(argumentsJSON: args, accountIds: accounts,
                                                       preferredAccount: nil, zone: rome) { _ in true }
        XCTAssertFalse(added.isError, added.text)
        XCTAssertTrue(added.text.hasPrefix("Added “Budget review” to the calendar Side project"))
        XCTAssertEqual(seen.posts, ["POST /calendar/v3/calendars/side@example.com/events"])
    }

    func testAvailabilityReadsFreeBusyOfTheShownCalendars() async {
        let integration = CalendarPanelDemo.makeIntegration(zone: rome)
        let result = await integration.askAIAvailability(
            argumentsJSON: #"{"start":"2026-12-10T08:00","end":"2026-12-10T18:00"}"#,
            accountIds: [CalendarPanelDemo.you], zone: rome)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("Busy times from Thu 10 Dec 2026 08:00"), result.text)
        XCTAssertTrue(result.text.contains("You (you@example.com)"), result.text)
        XCTAssertFalse(result.text.contains("Side project"), "not shown")

        let other = await integration.askAIAvailability(
            argumentsJSON: #"{"start":"2026-12-10T08:00","end":"2026-12-10T18:00"}"#,
            accountIds: [CalendarPanelDemo.you, "nobody@example.com"], zone: rome)
        XCTAssertTrue(other.text.hasSuffix("- nobody@example.com: could not be read"), other.text)
    }
}
