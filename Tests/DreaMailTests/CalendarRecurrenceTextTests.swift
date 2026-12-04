import XCTest

/// The Calendar panel's editor in the panel (DEC-129), its pure parts: a
/// series' rule in words, the "Repeat" menu of an existing event, the
/// "Event time zone" field's suggestions, "Discard unsaved changes?", the
/// rule a series takes and a series moved to another zone.
final class CalendarRecurrenceTextTests: XCTestCase {
    private let rome = TimeZone(identifier: "Europe/Rome")!

    /// Monday 7 December 2026, 10:00 in Rome.
    private var monday: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = rome
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 10))!
    }

    private func words(_ lines: String...) -> String? {
        CalendarRecurrenceText.describe(lines, start: monday, zone: rome)
    }

    func testRulesInWordsAsGoogleCalendar() {
        XCTAssertEqual(words("RRULE:FREQ=DAILY"), "Daily")
        XCTAssertEqual(words("RRULE:FREQ=DAILY;INTERVAL=3"), "Every 3 days")
        XCTAssertEqual(words("RRULE:FREQ=WEEKLY"), "Weekly on Monday", "the start's weekday")
        XCTAssertEqual(words("RRULE:FREQ=WEEKLY;BYDAY=FR,MO,WE"), "Weekly on Monday, Wednesday, Friday",
                       "Monday first, whatever the rule's order")
        XCTAssertEqual(words("RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH"), "Every 2 weeks on Tuesday, Thursday")
        XCTAssertEqual(words("RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR"), "Every weekday (Monday to Friday)")
        XCTAssertEqual(words("RRULE:FREQ=WEEKLY;BYDAY=SU,MO,TU,WE,TH,FR,SA"), "Weekly on all days")
        XCTAssertEqual(words("RRULE:FREQ=MONTHLY;BYDAY=1MO"), "Monthly on the first Monday")
        XCTAssertEqual(words("RRULE:FREQ=MONTHLY;BYDAY=-1FR"), "Monthly on the last Friday")
        XCTAssertEqual(words("RRULE:FREQ=MONTHLY;INTERVAL=2;BYDAY=3WE"), "Every 2 months on the third Wednesday")
        XCTAssertEqual(words("RRULE:FREQ=MONTHLY"), "Monthly on day 7", "the start's day")
        XCTAssertEqual(words("RRULE:FREQ=MONTHLY;BYMONTHDAY=15"), "Monthly on day 15")
        XCTAssertEqual(words("RRULE:FREQ=MONTHLY;BYMONTHDAY=-1"), "Monthly on the last day")
        XCTAssertEqual(words("RRULE:FREQ=YEARLY"), "Annually on December 7")
        XCTAssertEqual(words("RRULE:FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=21"), "Annually on March 21")
        XCTAssertEqual(words("RRULE:FREQ=YEARLY;INTERVAL=4"), "Every 4 years on December 7")
    }

    func testAnEndIsSaidAsUntilOrTimes() {
        XCTAssertEqual(words("RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR;COUNT=10"), "Weekly on Monday, Wednesday, Friday, 10 times")
        XCTAssertEqual(words("RRULE:FREQ=DAILY;COUNT=1"), "Daily, once")
        XCTAssertEqual(words("RRULE:FREQ=WEEKLY;UNTIL=20261231"), "Weekly on Monday, until Dec 31, 2026")
        // 23:00Z on 31 December is midnight on 1 January in Rome.
        XCTAssertEqual(words("RRULE:FREQ=MONTHLY;BYDAY=1MO;UNTIL=20261231T230000Z"),
                       "Monthly on the first Monday, until Jan 1, 2027", "the last day in the series' zone")
        XCTAssertEqual(words("RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;UNTIL=20270115"),
                       "Weekly on Monday, Tuesday, Wednesday, Thursday, Friday, until Jan 15, 2027",
                       "the weekday preset's name only without an end")
    }

    func testDeletedEventsDoNotChangeTheWords() {
        XCTAssertEqual(words("EXDATE;TZID=Europe/Rome:20261214T100000", "RRULE:FREQ=WEEKLY"), "Weekly on Monday")
    }

    func testWhatIsNotSaidExactlyIsCustom() {
        XCTAssertNil(words("RRULE:FREQ=MONTHLY;BYDAY=MO;BYSETPOS=1"), "BYSETPOS")
        XCTAssertNil(words("RRULE:FREQ=DAILY;BYHOUR=9,17"), "several a day")
        XCTAssertNil(words("RRULE:FREQ=HOURLY"))
        XCTAssertNil(words("RRULE:FREQ=WEEKLY", "RRULE:FREQ=MONTHLY"), "two rules")
        XCTAssertNil(words("RRULE:FREQ=WEEKLY", "RDATE;VALUE=DATE:20261225"), "extra dates")
        XCTAssertNil(words("RRULE:FREQ=MONTHLY;BYMONTHDAY=1,15"), "two month days")
        XCTAssertNil(words("RRULE:FREQ=MONTHLY;BYDAY=MO,TU"), "weekdays of a month without an ordinal")
        XCTAssertNil(words("RRULE:FREQ=YEARLY;BYMONTH=1,7"))
        XCTAssertNil(words("RRULE:FREQ=WEEKLY;COUNT=3;UNTIL=20261231"), "both ends")
        XCTAssertNil(words("RRULE:FREQ=WEEKLY;INTERVAL=0"))
        XCTAssertNil(words("RRULE:FREQ=WEEKLY;BYDAY=XX"))
        XCTAssertNil(words("RRULE:FREQ=WEEKLY;UNTIL=soon"))
        XCTAssertNil(words("not a rule"))
        // Another organizer's rule: numbers that would trap in `abs`.
        XCTAssertNil(words("RRULE:FREQ=MONTHLY;BYDAY=-9223372036854775808MO"))
        XCTAssertNil(words("RRULE:FREQ=MONTHLY;BYMONTHDAY=-9223372036854775808"))
        XCTAssertNil(words("RRULE:FREQ=YEARLY;BYMONTH=-9223372036854775808"))
        XCTAssertNil(CalendarRecurrenceText.describe([], start: monday, zone: rome))
    }

    func testTheRepeatMenuOfAnExistingEvent() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = rome
        XCTAssertEqual(CalendarRepeatMenu.currentTitle(series: false, recurrence: nil, start: monday, zone: rome),
                       "Does not repeat")
        XCTAssertEqual(CalendarRepeatMenu.currentTitle(series: true, recurrence: ["RRULE:FREQ=WEEKLY;BYDAY=MO,WE"],
                                                       start: monday, zone: rome), "Weekly on Monday, Wednesday")
        XCTAssertEqual(CalendarRepeatMenu.currentTitle(series: true, recurrence: nil, start: monday, zone: rome),
                       CalendarRepeatMenu.custom, "not read (offline): Custom…")
        XCTAssertEqual(CalendarRepeatMenu.currentTitle(series: true, recurrence: ["RRULE:FREQ=MONTHLY;BYSETPOS=2"],
                                                       start: monday, zone: rome), CalendarRepeatMenu.custom)
        // A series is not offered "Does not repeat", nor its own rule twice.
        XCTAssertEqual(CalendarRepeatMenu.presets(series: true, recurrence: ["RRULE:FREQ=WEEKLY;BYDAY=MO"],
                                                  start: monday, calendar: calendar),
                       [.daily, .monthly, .annually, .weekdays])
        XCTAssertEqual(CalendarRepeatMenu.presets(series: true, recurrence: ["RRULE:FREQ=WEEKLY;BYDAY=TU"],
                                                  start: monday, calendar: calendar),
                       [.daily, .weekly, .monthly, .annually, .weekdays])
        XCTAssertEqual(CalendarRepeatMenu.presets(series: false, recurrence: nil, start: monday, calendar: calendar),
                       [.daily, .weekly, .monthly, .annually, .weekdays])
    }

    func testTheZoneFieldSuggestsZones() {
        let ids = ["America/New_York", "America/North_Dakota/New_Salem", "Europe/Rome", "Asia/Tokyo", "Pacific/Auckland"]
        XCTAssertEqual(CalendarZoneChoices.matching("new york", in: ids), ["America/New_York"])
        XCTAssertEqual(CalendarZoneChoices.matching("new", in: ids), ["America/New_York", "America/North_Dakota/New_Salem"])
        XCTAssertEqual(CalendarZoneChoices.matching("ROME", in: ids), ["Europe/Rome"])
        XCTAssertEqual(CalendarZoneChoices.matching("o", limit: 2, in: ids).count, 2)
        XCTAssertEqual(CalendarZoneChoices.matching("  ", in: ids), [])
        XCTAssertTrue(CalendarZoneChoices.isZone("Europe/Rome"))
        XCTAssertFalse(CalendarZoneChoices.isZone("Europe/Atlantis"))
        XCTAssertFalse(CalendarZoneChoices.isZone("rome"), "Google takes an identifier, not a name")
    }

    func testOnlyRealChangesAskBeforeDiscarding() {
        let draft = CalendarEventDraft(accountId: "you@example.com", calendarId: "you@example.com",
                                       start: monday, end: monday.addingTimeInterval(3_600),
                                       timeZone: "Europe/Rome")
        var read = draft
        read.recurrence = ["RRULE:FREQ=DAILY"]
        XCTAssertFalse(CalendarEventDraft.hasUnsavedChanges(from: draft, to: read),
                       "the series' rule read meanwhile is no change of the user's")
        var typed = read
        typed.title = "Planning"
        XCTAssertTrue(CalendarEventDraft.hasUnsavedChanges(from: draft, to: typed))
        var picked = draft
        picked.repeats = .weekly
        picked.repeatEdited = true
        XCTAssertTrue(CalendarEventDraft.hasUnsavedChanges(from: draft, to: picked))
        var cached = draft
        cached.guests = ["Kim.Doe@Example.com"]
        var chips = cached
        chips.guests = ["kim.doe@example.com"]
        XCTAssertFalse(CalendarEventDraft.hasUnsavedChanges(from: cached, to: chips),
                       "Google's spelling of a guest is no change of the user's")
        var moved = draft
        moved.calendarId = "side@example.com"
        XCTAssertTrue(CalendarEventDraft.hasUnsavedChanges(from: draft, to: moved))
    }

    func testAPickedRuleKeepsTheSeriesOtherLines() {
        var d = CalendarEventDraft(accountId: "you@example.com", calendarId: "you@example.com",
                                   start: monday, end: monday.addingTimeInterval(3_600), timeZone: "Europe/Rome")
        d.repeats = .monthly
        d.repeatEdited = true
        let lines = CalendarEventBody.recurrence(d, current: ["EXDATE;TZID=Europe/Rome:20261214T100000",
                                                              "RRULE:FREQ=WEEKLY;BYDAY=MO"],
                                                 displayZone: .current)
        XCTAssertEqual(lines, ["EXDATE;TZID=Europe/Rome:20261214T100000", "RRULE:FREQ=MONTHLY;BYDAY=1MO"])
        // The series' end goes along: a finite series stays finite.
        XCTAssertEqual(CalendarEventBody.recurrence(d, current: ["RRULE:FREQ=WEEKLY;UNTIL=20270131"], displayZone: rome),
                       ["RRULE:FREQ=MONTHLY;BYDAY=1MO;UNTIL=20270131"])
        XCTAssertEqual(CalendarEventBody.recurrence(d, current: ["RRULE:FREQ=DAILY;COUNT=8"], displayZone: rome),
                       ["RRULE:FREQ=MONTHLY;BYDAY=1MO;COUNT=8"])
        // The weekday is the event's own zone's: Monday 10:00 in Rome is
        // 22:00 on Monday in Auckland.
        d.timeZone = "Pacific/Auckland"
        d.repeats = .weekly
        XCTAssertEqual(CalendarEventBody.recurrence(d, current: [], displayZone: rome), ["RRULE:FREQ=WEEKLY;BYDAY=MO"],
                       "22:00 on Monday in Auckland")
        d.repeats = .never
        XCTAssertEqual(CalendarEventBody.recurrence(d, current: ["RRULE:FREQ=DAILY"], displayZone: rome), [])
    }

    func testARulePickedOnAnExistingEventIsPatched() {
        let old = CalendarEventDraft(accountId: "you@example.com", calendarId: "you@example.com",
                                     start: monday, end: monday.addingTimeInterval(3_600), timeZone: "Europe/Rome")
        var new = old
        XCTAssertNil(CalendarEventBody.patch(from: old, to: new, displayZone: rome, requestId: "r")["recurrence"])
        new.repeats = .weekdays
        new.repeatEdited = true
        let body = CalendarEventBody.patch(from: old, to: new, displayZone: rome, requestId: "r")
        XCTAssertEqual(body["recurrence"] as? [String], ["RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR"])
        XCTAssertNil(body["start"], "the time is not sent again")
        XCTAssertTrue(CalendarEventBody.guestsSeeChange(from: old, to: new), "guests are asked, as for any field")
    }

    /// The series' zone changes with the clock kept: 10:00 in Rome becomes
    /// 10:00 in New York, the same day there, so no day change.
    func testASeriesTakesANewZoneOnTheSameDay() {
        let old = CalendarEventDraft(accountId: "you@example.com", calendarId: "you@example.com",
                                     start: monday, end: monday.addingTimeInterval(3_600), timeZone: "Europe/Rome")
        let new = old.movingZone(to: "America/New_York")
        XCTAssertTrue(CalendarEventBody.zoneChanged(from: old, to: new))
        XCTAssertNil(CalendarEventBody.seriesProblem(from: old, to: new, zone: rome))
        var otherDay = new
        otherDay.start = new.start.addingTimeInterval(86_400)
        otherDay.end = new.end.addingTimeInterval(86_400)
        XCTAssertEqual(CalendarEventBody.seriesProblem(from: old, to: otherDay, zone: rome),
                       CalendarEventBody.seriesDayMessage)
        // The master's date read in Rome, the new clock in New York.
        var romeCalendar = Calendar(identifier: .gregorian)
        romeCalendar.timeZone = rome
        let master = romeCalendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 3))!
        let york = TimeZone(identifier: "America/New_York")!
        let span = CalendarEventBody.seriesTime(masterStart: master, masterZone: rome, newStart: new.start,
                                                newEnd: new.end, eventZone: york)
        var yorkCalendar = Calendar(identifier: .gregorian)
        yorkCalendar.timeZone = york
        XCTAssertEqual(yorkCalendar.dateComponents([.year, .month, .day, .hour], from: span.start),
                       DateComponents(year: 2026, month: 11, day: 3, hour: 10),
                       "3 November as in Rome (still 2 November in New York then), at 10:00 there")
        XCTAssertEqual(span.duration, 3_600)
    }
}
