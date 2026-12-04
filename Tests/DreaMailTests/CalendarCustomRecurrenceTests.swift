import XCTest

/// "Custom recurrence" (DEC-132), its pure part: the dialog's choices make
/// the RRULE Google Calendar's own dialog makes, an RRULE opens the dialog
/// on the same choices, and the editor's menu says the rule in words.
final class CalendarCustomRecurrenceTests: XCTestCase {
    private typealias Custom = CalendarCustomRecurrence
    private let rome = TimeZone(identifier: "Europe/Rome")!

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 10) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = rome
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    /// Monday 7 December 2026, 10:00 in Rome: the first Monday.
    private var monday: Date { date(2026, 12, 7) }

    private func custom(_ change: (inout Custom) -> Void) -> Custom {
        var value = Custom(start: monday, zone: rome)
        change(&value)
        return value
    }

    private func rule(_ value: Custom, start: Date? = nil, allDay: Bool = false) -> String {
        value.rule(start: start ?? monday, zone: rome, allDay: allDay)
    }

    private func read(_ line: String, start: Date? = nil) -> Custom? {
        Custom(rule: line, start: start ?? monday, zone: rome)
    }

    // MARK: Dialog → RRULE

    func testGmailsDefaultsAreEveryWeekOnTheStartsDay() {
        let value = Custom(start: monday, zone: rome)
        XCTAssertEqual(value.interval, 1)
        XCTAssertEqual(value.unit, .week)
        XCTAssertEqual(value.weekdays, [1], "Monday")
        XCTAssertEqual(value.ends, .never)
        XCTAssertEqual(rule(value), "RRULE:FREQ=WEEKLY;BYDAY=MO")
    }

    func testTheChoicesMakeGooglesRule() {
        XCTAssertEqual(rule(custom {
            $0.interval = 2
            $0.weekdays = [3, 1]
            $0.ends = .after(5)
        }), "RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;COUNT=5", "Monday first, INTERVAL only past 1")
        XCTAssertEqual(rule(custom { $0.unit = .day }), "RRULE:FREQ=DAILY", "no BYDAY for days")
        XCTAssertEqual(rule(custom {
            $0.unit = .day
            $0.interval = 3
        }), "RRULE:FREQ=DAILY;INTERVAL=3")
        XCTAssertEqual(rule(custom { $0.weekdays = [0, 6, 5] }), "RRULE:FREQ=WEEKLY;BYDAY=FR,SA,SU",
                       "Sunday last")
        XCTAssertEqual(rule(custom { $0.unit = .month }), "RRULE:FREQ=MONTHLY;BYMONTHDAY=7", "the start's day")
        XCTAssertEqual(rule(custom {
            $0.unit = .month
            $0.monthlyOn = .weekday
        }), "RRULE:FREQ=MONTHLY;BYDAY=1MO", "the first Monday")
        XCTAssertEqual(rule(custom {
            $0.unit = .year
            $0.interval = 2
        }), "RRULE:FREQ=YEARLY;INTERVAL=2")
    }

    /// 28 December 2026 is the fourth Monday and the month's last.
    func testAMonthsLastWeekday() {
        let last = date(2026, 12, 28)
        let words = Custom.monthlyChoices(start: last, zone: rome).map(\.1)
        XCTAssertEqual(words, ["Monthly on day 28", "Monthly on the fourth Monday", "Monthly on the last Monday"])
        XCTAssertEqual(Custom.monthlyChoices(start: monday, zone: rome).map(\.1),
                       ["Monthly on day 7", "Monthly on the first Monday"], "no \"last\" on the 7th")
        var value = Custom(start: last, zone: rome)
        value.unit = .month
        value.monthlyOn = .lastWeekday
        XCTAssertEqual(rule(value, start: last), "RRULE:FREQ=MONTHLY;BYDAY=-1MO")
        value.monthlyOn = .weekday
        XCTAssertEqual(rule(value, start: last), "RRULE:FREQ=MONTHLY;BYDAY=4MO")
        // 29 December 2026 is the fifth Tuesday: Google calls it the last.
        let fifth = date(2026, 12, 29)
        XCTAssertEqual(Custom.monthlyChoices(start: fifth, zone: rome).map(\.1),
                       ["Monthly on day 29", "Monthly on the last Tuesday"])
    }

    func testAnEndDayIsUTCForATimedEventAndADateForAnAllDayOne() {
        let until = custom { $0.ends = .on(CalendarRecurrenceSplit.Day(year: 2026, month: 12, day: 31)) }
        // 23:59:59 on 31 December in Rome is 22:59:59 UTC.
        XCTAssertEqual(rule(until), "RRULE:FREQ=WEEKLY;BYDAY=MO;UNTIL=20261231T225959Z")
        XCTAssertEqual(rule(until, allDay: true), "RRULE:FREQ=WEEKLY;BYDAY=MO;UNTIL=20261231")
        // Summer time: 23:59:59 on 30 June in Rome is 21:59:59 UTC.
        let summer = custom { $0.ends = .on(CalendarRecurrenceSplit.Day(year: 2027, month: 6, day: 30)) }
        XCTAssertEqual(rule(summer), "RRULE:FREQ=WEEKLY;BYDAY=MO;UNTIL=20270630T215959Z")
    }

    func testAnEndBeforeTheStartIsRefused() {
        let before = custom { $0.ends = .on(CalendarRecurrenceSplit.Day(year: 2026, month: 12, day: 6)) }
        XCTAssertFalse(before.isValid(start: monday, zone: rome))
        let same = custom { $0.ends = .on(CalendarRecurrenceSplit.Day(year: 2026, month: 12, day: 7)) }
        XCTAssertTrue(same.isValid(start: monday, zone: rome), "the start's own day is the last one")
        var draft = CalendarEventDraft(accountId: "a", calendarId: "c", start: monday,
                                       end: monday.addingTimeInterval(3600), timeZone: rome.identifier)
        draft.custom = before
        XCTAssertEqual(CalendarEventBody.problem(draft), CalendarEventBody.repeatEndMessage, "Save is off")
    }

    // MARK: RRULE → dialog

    func testARuleOpensTheDialogOnItsChoices() {
        XCTAssertEqual(read("RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;COUNT=5"), custom {
            $0.interval = 2
            $0.weekdays = [1, 3]
            $0.ends = .after(5)
        })
        XCTAssertEqual(read("RRULE:FREQ=WEEKLY"), custom { _ in }, "the start's weekday")
        XCTAssertEqual(read("RRULE:FREQ=DAILY;INTERVAL=3"), custom {
            $0.unit = .day
            $0.interval = 3
        })
        XCTAssertEqual(read("RRULE:FREQ=MONTHLY;BYDAY=1MO"), custom {
            $0.unit = .month
            $0.monthlyOn = .weekday
        })
        XCTAssertEqual(read("RRULE:FREQ=MONTHLY"), custom { $0.unit = .month }, "the start's day")
        XCTAssertEqual(read("RRULE:FREQ=MONTHLY;BYMONTHDAY=7"), custom { $0.unit = .month })
        XCTAssertEqual(read("RRULE:FREQ=YEARLY;BYMONTH=12;BYMONTHDAY=7"), custom { $0.unit = .year })
        XCTAssertEqual(read("RRULE:FREQ=WEEKLY;BYDAY=MO;UNTIL=20261231T225959Z"), custom {
            $0.ends = .on(CalendarRecurrenceSplit.Day(year: 2026, month: 12, day: 31))
        }, "UNTIL read in the series' zone")
        XCTAssertEqual(read("RRULE:FREQ=WEEKLY;BYDAY=MO;UNTIL=20261231"), custom {
            $0.ends = .on(CalendarRecurrenceSplit.Day(year: 2026, month: 12, day: 31))
        })
        let last = date(2026, 12, 28)
        XCTAssertEqual(read("RRULE:FREQ=MONTHLY;BYDAY=-1MO", start: last)?.monthlyOn, .lastWeekday)
        XCTAssertEqual(read("RRULE:FREQ=MONTHLY;BYDAY=4MO", start: last)?.monthlyOn, .weekday)
    }

    /// Both directions give back what they started from.
    func testRoundTrips() {
        let lines = ["RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;COUNT=5", "RRULE:FREQ=DAILY",
                     "RRULE:FREQ=MONTHLY;INTERVAL=3;BYMONTHDAY=7",
                     "RRULE:FREQ=MONTHLY;BYDAY=1MO;UNTIL=20270630T215959Z",
                     "RRULE:FREQ=YEARLY;COUNT=10", "RRULE:FREQ=WEEKLY;WKST=SU;INTERVAL=2;BYDAY=MO,TH"]
        for line in lines {
            XCTAssertEqual(read(line).map { rule($0) }, line)
        }
        let choices = [custom { $0.unit = .day }, custom {
            $0.weekdays = [0, 1, 2, 3, 4, 5, 6]
            $0.ends = .after(999)
        }, custom {
            $0.unit = .month
            $0.monthlyOn = .weekday
            $0.interval = 12
        }]
        for value in choices {
            XCTAssertEqual(read(rule(value)), value)
        }
    }

    func testGooglesWeekStartIsKept() {
        let value = read("RRULE:FREQ=WEEKLY;WKST=SU;INTERVAL=2;BYDAY=MO,WE")
        XCTAssertEqual(value?.weekStart, "SU")
        XCTAssertEqual(value.map { rule($0) }, "RRULE:FREQ=WEEKLY;WKST=SU;INTERVAL=2;BYDAY=MO,WE",
                       "which weeks an every-2-weeks rule takes")
    }

    func testWhatTheDialogCannotShowIsNotRead() {
        XCTAssertNil(read("RRULE:FREQ=MONTHLY;BYDAY=MO;BYSETPOS=1"), "BYSETPOS")
        XCTAssertNil(read("RRULE:FREQ=HOURLY"))
        XCTAssertNil(read("RRULE:FREQ=MONTHLY;BYMONTHDAY=15"), "a day other than the start's")
        XCTAssertNil(read("RRULE:FREQ=MONTHLY;BYDAY=2TU"), "a weekday other than the start's")
        XCTAssertNil(read("RRULE:FREQ=MONTHLY;BYDAY=2MO"), "the start is the first Monday")
        XCTAssertNil(read("RRULE:FREQ=MONTHLY;BYDAY=-1MO"), "the 7th is not the last Monday")
        XCTAssertNil(read("RRULE:FREQ=MONTHLY;BYMONTHDAY=1,15"))
        XCTAssertNil(read("RRULE:FREQ=YEARLY;BYMONTH=1,6"))
        XCTAssertNil(read("RRULE:FREQ=WEEKLY;BYDAY=1MO"), "an ordinal in a weekly rule")
        XCTAssertNil(read("RRULE:FREQ=DAILY;BYDAY=MO"))
        XCTAssertNil(read("RRULE:FREQ=WEEKLY;COUNT=5;UNTIL=20261231"), "RFC 5545 forbids both")
        XCTAssertNil(read("RRULE:FREQ=WEEKLY;INTERVAL=0"))
        XCTAssertNil(read("RRULE:FREQ=WEEKLY;INTERVAL=1000"))
        XCTAssertNil(read("RRULE:FREQ=WEEKLY;COUNT=1000"))
        XCTAssertNil(read("RRULE:FREQ=WEEKLY;UNTIL=soon"))
        XCTAssertNil(read("EXDATE:20261214T090000Z"))
    }

    // MARK: Editor

    private func draft() -> CalendarEventDraft {
        CalendarEventDraft(accountId: "a", calendarId: "c", start: monday, end: monday.addingTimeInterval(3600),
                           timeZone: rome.identifier)
    }

    private var romeCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = rome
        return calendar
    }

    func testTheMenuSaysTheCustomRuleInWords() {
        var d = draft()
        XCTAssertNil(CalendarRepeatMenu.customTitle(d, calendar: romeCalendar), "no custom rule, no entry")
        d.custom = custom {
            $0.interval = 2
            $0.weekdays = [1, 3]
            $0.ends = .after(5)
        }
        XCTAssertEqual(CalendarRepeatMenu.customTitle(d, calendar: romeCalendar),
                       "Every 2 weeks on Monday, Wednesday, 5 times")
        d.custom = custom {
            $0.unit = .month
            $0.monthlyOn = .weekday
            $0.ends = .on(CalendarRecurrenceSplit.Day(year: 2027, month: 6, day: 30))
        }
        XCTAssertEqual(CalendarRepeatMenu.customTitle(d, calendar: romeCalendar),
                       "Monthly on the first Monday, until Jun 30, 2027")
    }

    func testTheDialogOpensOnWhatTheMenuHas() {
        var d = draft()
        XCTAssertEqual(Custom.prefill(d, existing: false, zone: rome),
                       Custom.Opened(value: custom { _ in }, fromRule: false), "Gmail's defaults")
        d.repeats = .monthly
        XCTAssertEqual(Custom.prefill(d, existing: false, zone: rome), Custom.Opened(value: custom {
            $0.unit = .month
            $0.monthlyOn = .weekday
        }, fromRule: true), "the preset picked")
        d.repeats = .weekdays
        XCTAssertEqual(Custom.prefill(d, existing: false, zone: rome).value.weekdays, [1, 2, 3, 4, 5])

        var series = draft()
        series.recurrence = ["EXDATE;TZID=Europe/Rome:20261214T100000", "RRULE:FREQ=DAILY;INTERVAL=2;COUNT=8"]
        XCTAssertEqual(Custom.prefill(series, existing: true, zone: rome).value, custom {
            $0.unit = .day
            $0.interval = 2
            $0.ends = .after(8)
        }, "an existing series' own rule")
        series.custom = custom { $0.unit = .year }
        XCTAssertEqual(Custom.prefill(series, existing: true, zone: rome).value, series.custom,
                       "the rule made before")
    }

    /// A finite series never becomes endless unseen: a dialog that cannot
    /// read the series' rule, or opens on a preset, shows its end.
    func testASeriesEndIsKeptWhereTheRuleIsNotRead() {
        var series = draft()
        series.recurrence = ["RRULE:FREQ=MONTHLY;BYDAY=MO;BYSETPOS=1;COUNT=10"]
        let opened = Custom.prefill(series, existing: true, zone: rome)
        XCTAssertFalse(opened.fromRule, "BYSETPOS: the defaults")
        XCTAssertEqual(opened.value, custom { $0.ends = .after(10) }, "with the series' COUNT")
        series.recurrence = ["RRULE:FREQ=DAILY;UNTIL=20261231T225959Z"]
        series.repeatEdited = true
        series.repeats = .weekly
        XCTAssertEqual(Custom.prefill(series, existing: true, zone: rome).value.ends,
                       .on(CalendarRecurrenceSplit.Day(year: 2026, month: 12, day: 31)), "a preset picked first")
        series.recurrence = ["RRULE:FREQ=DAILY"]
        XCTAssertEqual(Custom.prefill(series, existing: true, zone: rome).value.ends, .never, "an endless series")
    }

    /// The start moved to a fifth Monday: "the fourth" is no longer listed.
    func testAFifthWeekdayOpensAsTheLast() {
        var d = draft()
        d.custom = custom {
            $0.unit = .month
            $0.monthlyOn = .weekday
        }
        d.start = date(2026, 11, 30)
        XCTAssertEqual(Custom.prefill(d, existing: false, zone: rome).value.monthlyOn, .lastWeekday)
    }

    func testDoneChangesTheDraftOnlyAfterAChange() {
        var series = draft()
        series.recurrence = ["RRULE:FREQ=WEEKLY;BYDAY=MO"]
        let opened = Custom.prefill(series, existing: true, zone: rome)
        XCTAssertTrue(opened.fromRule)
        XCTAssertEqual(Custom.applying(opened.value, opened: opened, to: series, existing: true), series,
                       "Done on the series' own rule, unchanged")
        let chosen = custom { $0.interval = 2 }
        let applied = Custom.applying(chosen, opened: opened, to: series, existing: true)
        XCTAssertEqual(applied.custom, chosen)
        XCTAssertTrue(applied.repeatEdited, "an existing event: the whole series (DEC-129)")
        XCTAssertTrue(CalendarEventBody.repeatChanged(from: series, to: applied), "guests see it: Gmail's prompt")
        var preset = draft()
        preset.repeats = .daily
        let fresh = Custom.applying(chosen, opened: opened, to: preset, existing: false)
        XCTAssertEqual(fresh.repeats, .never, "the custom rule replaces the preset")
        XCTAssertFalse(fresh.repeatEdited, "a new event has no series to change")
    }

    /// As Gmail: Done on the defaults of an event that does not repeat
    /// makes it repeat weekly on the start's day.
    func testDoneOnTheDefaultsSetsThem() {
        for existing in [false, true] {
            let d = draft()
            let opened = Custom.prefill(d, existing: existing, zone: rome)
            XCTAssertFalse(opened.fromRule)
            let applied = Custom.applying(opened.value, opened: opened, to: d, existing: existing)
            XCTAssertEqual(applied.custom, custom { _ in }, "existing: \(existing)")
            XCTAssertEqual(CalendarRepeatMenu.customTitle(applied, calendar: romeCalendar), "Weekly on Monday")
            XCTAssertEqual(applied.repeatEdited, existing)
        }
    }

    func testANewEventIsInsertedWithTheCustomRule() {
        var d = draft()
        d.custom = custom {
            $0.interval = 2
            $0.weekdays = [1, 3]
            $0.ends = .after(5)
        }
        let body = CalendarEventBody.insert(d, displayZone: rome, requestId: "r")
        XCTAssertEqual(body["recurrence"] as? [String], ["RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;COUNT=5"])
        XCTAssertTrue(d.repeatsAtAll)
        d.isAllDay = true
        d.custom?.ends = .on(CalendarRecurrenceSplit.Day(year: 2026, month: 12, day: 31))
        XCTAssertEqual(CalendarEventBody.insert(d, displayZone: rome, requestId: "r")["recurrence"] as? [String],
                       ["RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;UNTIL=20261231"], "an all-day event: a DATE")
    }

    /// A custom rule on a series keeps its deleted events (EXDATE), and
    /// ends as chosen in the dialog, not as the old rule did.
    func testASeriesTakesTheCustomRuleWithItsOwnEnd() {
        var d = draft()
        d.repeatEdited = true
        d.custom = custom {
            $0.weekdays = [1, 3]
            $0.ends = .never
        }
        let current = ["EXDATE;TZID=Europe/Rome:20261214T100000", "RRULE:FREQ=WEEKLY;BYDAY=MO;COUNT=10"]
        XCTAssertEqual(CalendarEventBody.recurrence(d, current: current, displayZone: rome),
                       ["EXDATE;TZID=Europe/Rome:20261214T100000", "RRULE:FREQ=WEEKLY;BYDAY=MO,WE"])
        d.custom = nil
        d.repeats = .daily
        XCTAssertEqual(CalendarEventBody.recurrence(d, current: current, displayZone: rome).last,
                       "RRULE:FREQ=DAILY;COUNT=10", "a preset still keeps the series' end")
    }
}
