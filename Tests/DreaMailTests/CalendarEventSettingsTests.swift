import XCTest

/// Busy / Free, visibility and notifications of the panel's editor
/// (DEC-131): the rows' words, Google's `reminders` read and written, the
/// cache's columns, and the request bodies. Pure: no request, no database.
final class CalendarEventSettingsTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    private func decode<T: Decodable>(_ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func draft() -> CalendarEventDraft {
        CalendarEventDraft(accountId: "a@example.com", calendarId: "a@example.com",
                           start: Date(timeIntervalSince1970: 1_796_000_400),
                           end: Date(timeIntervalSince1970: 1_796_004_000), timeZone: "Europe/Rome")
    }

    // MARK: Rows

    func testRowsAreSaidAsGoogleCalendar() {
        func text(_ minutes: Int, _ method: String = CalendarReminder.popup) -> String {
            CalendarReminder(method: method, minutes: minutes).text
        }
        XCTAssertEqual(text(30), "30 minutes before")
        XCTAssertEqual(text(1), "1 minute before")
        XCTAssertEqual(text(60), "1 hour before")
        XCTAssertEqual(text(90), "90 minutes before")
        XCTAssertEqual(text(2_880), "2 days before")
        XCTAssertEqual(text(10_080), "1 week before")
        XCTAssertEqual(text(20_160), "2 weeks before")
        XCTAssertEqual(text(0), "0 minutes before")
        XCTAssertEqual(text(1_440, CalendarReminder.email), "1 day before, by email")
    }

    func testARowsCountAndUnitGiveItsMinutes() {
        let row = CalendarReminder(method: CalendarReminder.email, minutes: 30)
        XCTAssertEqual(row.with(count: 2, unit: .hours), CalendarReminder(method: CalendarReminder.email, minutes: 120))
        XCTAssertEqual(row.with(count: 3, unit: .weeks).minutes, 30_240)
        XCTAssertEqual(row.with(count: -1, unit: .days).minutes, 0, "never after the start")
        let huge = row.with(count: Int.max, unit: .weeks)
        XCTAssertGreaterThan(huge.minutes, CalendarReminder.maxMinutes, "no overflow, and refused")
        XCTAssertNotNil(CalendarReminders.edited([huge]).problem)
        XCTAssertEqual(CalendarReminder.added, CalendarReminder(method: "popup", minutes: 30))
    }

    // MARK: Google's reminders

    func testGooglesRemindersAreRead() throws {
        XCTAssertEqual(CalendarReminders(google: nil), .calendarDefault, "none: the calendar's")
        XCTAssertEqual(CalendarReminders(google: try decode(#"{"useDefault":true}"#)), .calendarDefault)
        let own = CalendarReminders(google: try decode(
            #"{"useDefault":false,"overrides":[{"method":"popup","minutes":10},{"method":"email","minutes":1440}]}"#))
        XCTAssertEqual(own, CalendarReminders(useDefault: false, overrides: [
            CalendarReminder(method: "popup", minutes: 10), CalendarReminder(method: "email", minutes: 1_440)]))
        XCTAssertEqual(CalendarReminders(google: try decode(#"{"useDefault":false}"#)),
                       CalendarReminders(useDefault: false, overrides: []), "no notification at all")
    }

    func testRemindersNotWrittenBackAsTheyCameAreUnreadable() throws {
        XCTAssertNil(CalendarReminders(google: try decode(
            #"{"useDefault":false,"overrides":[{"method":"sms","minutes":10}]}"#)), "an unknown method")
        XCTAssertNil(CalendarReminders(google: try decode(
            #"{"useDefault":false,"overrides":[{"method":"popup","minutes":50000}]}"#)), "past four weeks")
        XCTAssertNil(CalendarReminders(google: try decode(
            #"{"useDefault":false,"overrides":[{"method":"popup"}]}"#)), "no time")
        let six = (1...6).map { #"{"method":"popup","minutes":\#($0)}"# }.joined(separator: ",")
        XCTAssertNil(CalendarReminders(google: try decode(#"{"useDefault":false,"overrides":[\#(six)]}"#)))
    }

    func testRemindersBody() {
        XCTAssertEqual(CalendarReminders.calendarDefault.body as NSDictionary, ["useDefault": true])
        let own = CalendarReminders.edited([CalendarReminder(method: "popup", minutes: 10),
                                            CalendarReminder(method: "email", minutes: 60)])
        XCTAssertEqual(own.body as NSDictionary, [
            "useDefault": false,
            "overrides": [["method": "popup", "minutes": 10], ["method": "email", "minutes": 60]],
        ])
        XCTAssertEqual(CalendarReminders.edited([]).body as NSDictionary, ["useDefault": false, "overrides": [] as [Any]],
                       "every row removed: no notification")
    }

    func testWhatGoogleRefusesIsAProblem() {
        var d = draft()
        XCTAssertNil(CalendarEventBody.problem(d))
        d.reminders = .edited(Array(repeating: CalendarReminder.added, count: 6))
        XCTAssertEqual(CalendarEventBody.problem(d), "An event can have at most 5 notifications.")
        d.reminders = .edited([CalendarReminder(method: "popup", minutes: 40_321)])
        XCTAssertEqual(CalendarEventBody.problem(d), "A notification can be at most 4 weeks before the event.")
        d.reminders = .edited([CalendarReminder(method: "popup", minutes: 40_320)])
        XCTAssertNil(CalendarEventBody.problem(d))
    }

    func testTheRowsShownAreTheCalendarsUntilEdited() {
        let defaults = [CalendarReminder(method: "popup", minutes: 30)]
        XCTAssertEqual(CalendarReminders.calendarDefault.shown(defaults: defaults), defaults)
        let own = CalendarReminders.edited([CalendarReminder(method: "email", minutes: 10)])
        XCTAssertEqual(own.shown(defaults: defaults), own.overrides)
    }

    // MARK: Cache

    func testCacheColumnsRoundTrip() throws {
        XCTAssertNil(CalendarReminders.calendarDefault.cached)
        XCTAssertEqual(CalendarReminders.fromCache(nil), .calendarDefault)
        XCTAssertEqual(CalendarReminders.fromCache("not json"), .calendarDefault)
        let own = CalendarReminders.edited([CalendarReminder(method: "email", minutes: 10)])
        XCTAssertEqual(CalendarReminders.fromCache(own.cached), own)

        let defaults: [GEventReminder] = try decode(
            #"[{"method":"popup","minutes":30},{"method":"sms","minutes":5},{"method":"email","minutes":1440}]"#)
        XCTAssertEqual(CalendarReminders.defaults(fromCache: CalendarReminders.cachedDefaults(defaults)),
                       [CalendarReminder(method: "popup", minutes: 30), CalendarReminder(method: "email", minutes: 1_440)],
                       "only the readable ones")
        XCTAssertNil(CalendarReminders.defaults(fromCache: nil), "not known: never shown as none")
        XCTAssertNil(CalendarReminders.cachedDefaults(nil), "Google sent none")
        XCTAssertEqual(CalendarReminders.defaults(fromCache: CalendarReminders.cachedDefaults([])), [])
    }

    func testVisibilityAsGooglesEditorShowsIt() {
        XCTAssertEqual(CalendarVisibility(google: nil), .default)
        XCTAssertEqual(CalendarVisibility(google: "default"), .default)
        XCTAssertEqual(CalendarVisibility(google: "public"), .public)
        XCTAssertEqual(CalendarVisibility(google: "private"), .private)
        XCTAssertEqual(CalendarVisibility(google: "confidential"), .private)
        XCTAssertEqual(CalendarVisibility.allCases.map(\.title), ["Default visibility", "Public", "Private"])
    }

    /// The "?" opens Google Calendar Help's article on event visibility in
    /// the browser, as Google's own "?" does: no popover, no text of ours.
    /// The source is read because a runner reads neither tooltips nor the
    /// browser a click would open.
    func testTheVisibilityQuestionMarkOpensGooglesHelp() throws {
        XCTAssertEqual(CalendarVisibility.helpURL.absoluteString,
                       "https://support.google.com/calendar/answer/34580")
        let source = try ForkIdentityTests.repoFile("Sources/DreaMail/UI/CalendarEventEditor.swift")
        let start = try XCTUnwrap(source.range(of: "private struct VisibilityHelp: View {"))
        let end = try XCTUnwrap(source.range(of: "\n}\n", range: start.upperBound..<source.endIndex))
        let help = String(source[start.lowerBound..<end.upperBound])
        XCTAssertTrue(help.contains("Button { openURL(CalendarVisibility.helpURL) }"), help)
        XCTAssertTrue(help.contains(".help(\"About visibility\")"), help)
        XCTAssertTrue(help.contains(".accessibilityIdentifier(\"calendarEditorVisibilityHelp\")"), help)
        XCTAssertFalse(help.contains(".popover("), help)
    }

    func testTheCacheKeepsAnEventsSettings() throws {
        let calendar = CalendarPanelCalendarRecord(
            accountId: "a@example.com", calendarId: "a@example.com", name: "Me", colorHex: "#039be5",
            textHex: nil, accessRole: "owner", timeZone: "UTC", isPrimary: true, googleSelected: true,
            userShown: nil, position: 0, refreshedAt: nil)
        func record(_ extra: String) throws -> CalendarPanelEventRecord {
            let event: GCalendarEvent = try decode(
                #"{"id":"e","status":"confirmed","start":{"dateTime":"2026-12-01T10:00:00Z"},"#
                    + #""end":{"dateTime":"2026-12-01T11:00:00Z"}\#(extra)}"#)
            return try XCTUnwrap(CalendarPanelStore.record(event, accountId: "a@example.com", calendar: calendar,
                                                           calendarTimeZone: "UTC", fallback: utc, palette: nil))
        }
        let plain = try record("")
        XCTAssertNil(plain.transparency)
        XCTAssertNil(plain.visibility)
        XCTAssertNil(plain.reminders)
        XCTAssertFalse(plain.remindersLossy)
        let d = CalendarEventDraft(plain, zone: utc)
        XCTAssertTrue(d.busy)
        XCTAssertEqual(d.visibility, .default)
        XCTAssertEqual(d.reminders, .calendarDefault)

        let set = try record(#","transparency":"transparent","visibility":"confidential","#
            + #""reminders":{"useDefault":false,"overrides":[{"method":"email","minutes":60}]}"#)
        XCTAssertEqual(set.transparency, "transparent")
        XCTAssertEqual(set.visibility, "confidential")
        let read = CalendarEventDraft(set, zone: utc)
        XCTAssertFalse(read.busy)
        XCTAssertEqual(read.visibility, .private)
        XCTAssertEqual(read.reminders, .edited([CalendarReminder(method: "email", minutes: 60)]))

        let odd = try record(#","visibility":"<script>","reminders":{"useDefault":false,"#
            + #""overrides":[{"method":"sms","minutes":10}]}"#)
        XCTAssertNil(odd.visibility, "only Google's values are kept")
        XCTAssertTrue(odd.remindersLossy, "left alone by the editor")
        XCTAssertNil(odd.reminders)
    }

    // MARK: Bodies

    func testANewEventSendsOnlyWhatIsNotGooglesDefault() {
        var d = draft()
        var body = CalendarEventBody.insert(d, displayZone: utc, requestId: "r")
        XCTAssertNil(body["transparency"])
        XCTAssertNil(body["visibility"])
        XCTAssertNil(body["reminders"], "the calendar's notifications: Google's default")

        d.busy = false
        d.visibility = .private
        d.reminders = .edited([CalendarReminder(method: "popup", minutes: 10)])
        body = CalendarEventBody.insert(d, displayZone: utc, requestId: "r")
        XCTAssertEqual(body["transparency"] as? String, "transparent")
        XCTAssertEqual(body["visibility"] as? String, "private")
        XCTAssertEqual(body["reminders"] as? NSDictionary,
                       ["useDefault": false, "overrides": [["method": "popup", "minutes": 10]]])
    }

    func testAPatchSendsOnlyTheSettingsThatChanged() {
        let old = draft()
        XCTAssertTrue(CalendarEventBody.patch(from: old, to: old, displayZone: utc, requestId: "r").isEmpty)

        var free = old
        free.busy = false
        XCTAssertEqual(CalendarEventBody.patch(from: old, to: free, displayZone: utc, requestId: "r") as NSDictionary,
                       ["transparency": "transparent"])
        XCTAssertEqual(CalendarEventBody.patch(from: free, to: old, displayZone: utc, requestId: "r") as NSDictionary,
                       ["transparency": "opaque"], "back to Busy")

        var shown = old
        shown.visibility = .public
        XCTAssertEqual(CalendarEventBody.patch(from: old, to: shown, displayZone: utc, requestId: "r") as NSDictionary,
                       ["visibility": "public"])
        XCTAssertEqual(CalendarEventBody.patch(from: shown, to: old, displayZone: utc, requestId: "r") as NSDictionary,
                       ["visibility": "default"])

        var own = old
        own.reminders = .edited([CalendarReminder(method: "popup", minutes: 10)])
        XCTAssertEqual(CalendarEventBody.patch(from: old, to: own, displayZone: utc, requestId: "r") as NSDictionary,
                       ["reminders": ["useDefault": false, "overrides": [["method": "popup", "minutes": 10]]]])
        XCTAssertEqual(CalendarEventBody.patch(from: own, to: old, displayZone: utc, requestId: "r") as NSDictionary,
                       ["reminders": ["useDefault": true]])
    }

    func testSettingsNeverAskToTellGuests() {
        var old = draft()
        old.guests = ["g@example.com"]
        var new = old
        new.busy = false
        new.visibility = .private
        new.reminders = .edited([])
        XCTAssertTrue(CalendarEventBody.settingsChanged(from: old, to: new))
        XCTAssertFalse(CalendarEventBody.guestsSeeChange(from: old, to: new))
        XCTAssertNil(CalendarGuestPrompt.forUpdate(from: old, to: new))
        new.title = "Renamed"
        XCTAssertEqual(CalendarGuestPrompt.forUpdate(from: old, to: new), .update, "the title still asks")
    }

    func testANewSeriesFromThisAndFollowingTakesTheChangedSettings() {
        let old = draft()
        var new = old
        new.busy = false
        new.reminders = .edited([CalendarReminder(method: "email", minutes: 60)])
        let instance: [String: Any] = ["summary": "S", "visibility": "private", "transparency": "opaque",
                                       "reminders": ["useDefault": true]]
        let made = CalendarEventBody.following(instance, from: old, to: new, recurrence: ["RRULE:FREQ=DAILY"],
                                               id: "n", displayZone: utc, requestId: "r").body
        XCTAssertEqual(made["transparency"] as? String, "transparent")
        XCTAssertEqual(made["visibility"] as? String, "private", "unchanged: the instance's")
        XCTAssertEqual(made["reminders"] as? NSDictionary,
                       ["useDefault": false, "overrides": [["method": "email", "minutes": 60]]])
    }

    func testUnsavedChangesCountTheSettings() {
        let initial = draft()
        var d = initial
        XCTAssertFalse(CalendarEventDraft.hasUnsavedChanges(from: initial, to: d))
        d.visibility = .public
        XCTAssertTrue(CalendarEventDraft.hasUnsavedChanges(from: initial, to: d))
    }
}
