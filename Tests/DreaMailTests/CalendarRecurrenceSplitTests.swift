import XCTest
@testable import DreaMail

/// "This and following events" (PR 5, §10.5): the pure RRULE split. The old
/// series ends before the chosen instance (`UNTIL`: UTC for a timed series,
/// a DATE for an all-day one), the new one starts at it with `COUNT`
/// recounted, its weekday or month day moved with the event, and the
/// deleted instances after the split carried over as EXDATE.
final class CalendarRecurrenceSplitTests: XCTestCase {
    typealias Split = CalendarRecurrenceSplit
    typealias Day = CalendarRecurrenceSplit.Day

    private let rome = TimeZone(identifier: "Europe/Rome")!
    private let newYork = TimeZone(identifier: "America/New_York")!
    private let utc = TimeZone(identifier: "UTC")!

    private func day(_ text: String) -> Day { Day(text)! }

    private func at(_ text: String, _ hour: Int, _ minute: Int = 0, in zone: TimeZone) -> Date {
        day(text).date(at: (hour, minute, 0), in: zone)!
    }

    private func series(_ recurrence: [String], first: String, allDay: Bool = false,
                        zone: TimeZone? = nil) -> Split.Series {
        Split.Series(recurrence: recurrence, firstDay: day(first), isAllDay: allDay, zone: zone ?? rome)
    }

    private func split(_ text: String, hour: Int = 9, in zone: TimeZone? = nil) -> Split.Split {
        Split.Split(originalStart: at(text, hour, in: zone ?? rome), originalDay: day(text))
    }

    private func timed(_ text: String, _ hour: Int = 9, _ minute: Int = 0, in zone: TimeZone? = nil) -> Split.NewStart {
        Split.NewStart(day: day(text), clock: (hour, minute, 0), zone: zone ?? rome)
    }

    // MARK: Days

    func testDaysCountAndNameWeekdays() {
        XCTAssertEqual(Day(year: 1970, month: 1, day: 1).ordinal, 0)
        XCTAssertEqual(Day(year: 1970, month: 1, day: 1).weekday, 4, "a Thursday")
        XCTAssertEqual(day("20261204").weekday, 5, "4 December 2026 is a Friday")
        XCTAssertEqual(Day(ordinal: day("20240228").ordinal + 1), day("20240229"), "leap day")
        XCTAssertEqual(day("20261231").adding(days: 1), day("20270101"))
        XCTAssertNil(Day("20260230"))
        XCTAssertEqual(Day("2026-12-04"), day("20261204"))
    }

    // MARK: UNTIL

    /// Timed: UNTIL is UTC, one second before the instance's original
    /// start, whatever the zone and summer time.
    func testTimedSplitEndsTheOldRuleInUTCJustBeforeTheInstance() throws {
        let plan = try Split.plan(series(["RRULE:FREQ=WEEKLY;BYDAY=TU"], first: "20261020"),
                                  split: split("20261208"), new: timed("20261208"))
        XCTAssertEqual(plan.old, ["RRULE:FREQ=WEEKLY;BYDAY=TU;UNTIL=20261208T075959Z"], "09:00 in Rome, winter")
        XCTAssertEqual(plan.new, ["RRULE:FREQ=WEEKLY;BYDAY=TU"], "same day, same rule")

        let summer = try Split.plan(series(["RRULE:FREQ=DAILY"], first: "20260601"),
                                    split: split("20260715"), new: nil)
        XCTAssertEqual(summer.old, ["RRULE:FREQ=DAILY;UNTIL=20260715T065959Z"], "09:00 in Rome, summer (+02:00)")
        XCTAssertNil(summer.new, "a delete writes only the old series")
    }

    /// All-day: UNTIL is the day before, as a DATE.
    func testAllDaySplitEndsTheOldRuleOnTheDayBefore() throws {
        let s = series(["RRULE:FREQ=MONTHLY;BYMONTHDAY=1"], first: "20260101", allDay: true)
        let plan = try Split.plan(s, split: Split.Split(originalStart: at("20260301", 0, in: rome),
                                                        originalDay: day("20260301")),
                                  new: Split.NewStart(day: day("20260301"), clock: nil, zone: rome))
        XCTAssertEqual(plan.old, ["RRULE:FREQ=MONTHLY;BYMONTHDAY=1;UNTIL=20260228"])
        XCTAssertEqual(plan.new, ["RRULE:FREQ=MONTHLY;BYMONTHDAY=1"])
    }

    func testAnExistingUntilIsReplacedAndCarriedToTheNewSeries() throws {
        let s = series(["RRULE:FREQ=WEEKLY;UNTIL=20261231T225959Z;BYDAY=MO"], first: "20261005")
        let plan = try Split.plan(s, split: split("20261116"), new: timed("20261116", 10, 30))
        XCTAssertEqual(plan.old, ["RRULE:FREQ=WEEKLY;UNTIL=20261116T075959Z;BYDAY=MO"])
        XCTAssertEqual(plan.new, ["RRULE:FREQ=WEEKLY;UNTIL=20261231T225959Z;BYDAY=MO"],
                       "the end of the same last day, at any new time of day")
    }

    /// Timed to all-day and back: UNTIL takes the new series' form.
    func testUntilFollowsTheNewSeriesForm() throws {
        let timedSeries = series(["RRULE:FREQ=DAILY;UNTIL=20261220T080000Z"], first: "20261201")
        let toAllDay = try Split.plan(timedSeries, split: split("20261210"),
                                      new: Split.NewStart(day: day("20261210"), clock: nil, zone: rome))
        XCTAssertEqual(toAllDay.new, ["RRULE:FREQ=DAILY;UNTIL=20261220"])

        let allDaySeries = series(["RRULE:FREQ=DAILY;UNTIL=20261220"], first: "20261201", allDay: true)
        let toTimed = try Split.plan(allDaySeries,
                                     split: Split.Split(originalStart: at("20261210", 0, in: rome),
                                                        originalDay: day("20261210")),
                                     new: timed("20261210", 15))
        XCTAssertEqual(toTimed.old, ["RRULE:FREQ=DAILY;UNTIL=20261209"])
        XCTAssertEqual(toTimed.new, ["RRULE:FREQ=DAILY;UNTIL=20261220T225959Z"], "23:59:59 in Rome, in UTC")
    }

    // MARK: COUNT

    func testCountIsRecountedForTheNewSeriesAndNeverKeptBesideUntil() throws {
        // Ten Mondays from 5 October; the split is the fourth (26 October).
        let s = series(["RRULE:FREQ=WEEKLY;COUNT=10;BYDAY=MO"], first: "20261005")
        let plan = try Split.plan(s, split: split("20261026"), new: timed("20261026"))
        XCTAssertEqual(plan.old, ["RRULE:FREQ=WEEKLY;BYDAY=MO;UNTIL=20261026T075959Z"], "no COUNT beside UNTIL")
        XCTAssertEqual(plan.new, ["RRULE:FREQ=WEEKLY;COUNT=7;BYDAY=MO"], "ten less the three before")
    }

    func testCountWithSeveralWeekdaysAndAnInterval() throws {
        // Every other week on Monday and Thursday, from Monday 5 January.
        // Before 19 January: 5, 8 January (the next week is skipped).
        let s = series(["RRULE:FREQ=WEEKLY;INTERVAL=2;COUNT=6;BYDAY=MO,TH"], first: "20260105")
        let plan = try Split.plan(s, split: split("20260119"), new: timed("20260119"))
        XCTAssertEqual(plan.new, ["RRULE:FREQ=WEEKLY;INTERVAL=2;COUNT=4;BYDAY=MO,TH"])
    }

    /// EXDATE takes events out of the set, not out of COUNT (RFC 5545).
    func testCountIgnoresExcludedDays() throws {
        let s = series(["RRULE:FREQ=DAILY;COUNT=5", "EXDATE;TZID=Europe/Rome:20261202T090000"], first: "20261201")
        let plan = try Split.plan(s, split: split("20261203"), new: timed("20261203"))
        XCTAssertEqual(plan.new, ["RRULE:FREQ=DAILY;COUNT=3"], "1 and 2 December count, deleted or not")
    }

    func testCountOnMonthlyOrdinalAndLastDay() throws {
        // The second Tuesday: 13 Jan, 10 Feb, 10 Mar, 14 Apr; split on 14 Apr.
        let tuesday = series(["RRULE:FREQ=MONTHLY;BYDAY=2TU;COUNT=12"], first: "20260113")
        XCTAssertEqual(try Split.plan(tuesday, split: split("20260414"), new: timed("20260414")).new,
                       ["RRULE:FREQ=MONTHLY;BYDAY=2TU;COUNT=9"])
        // The last day of each month: 31 Jan, 28 Feb, 31 Mar; split on 30 Apr.
        let last = series(["RRULE:FREQ=MONTHLY;BYMONTHDAY=-1;COUNT=4"], first: "20260131")
        XCTAssertEqual(try Split.plan(last, split: split("20260430"), new: timed("20260430")).new,
                       ["RRULE:FREQ=MONTHLY;BYMONTHDAY=-1;COUNT=1"])
        // The 31st: months without one are skipped (Feb, Apr).
        let thirtyFirst = series(["RRULE:FREQ=MONTHLY;COUNT=5"], first: "20260131")
        XCTAssertEqual(try Split.plan(thirtyFirst, split: split("20260531"), new: timed("20260531")).new,
                       ["RRULE:FREQ=MONTHLY;COUNT=3"], "31 Jan and 31 Mar before")
    }

    func testCountOnYearlyAcrossALeapDay() throws {
        let s = series(["RRULE:FREQ=YEARLY;COUNT=10"], first: "20240229", allDay: true)
        let plan = try Split.plan(s, split: Split.Split(originalStart: at("20320229", 0, in: rome),
                                                        originalDay: day("20320229")),
                                  new: Split.NewStart(day: day("20320229"), clock: nil, zone: rome))
        XCTAssertEqual(plan.new, ["RRULE:FREQ=YEARLY;COUNT=8"], "2024 and 2028 before; no 29 Feb in between")
    }

    // MARK: Day changes (BYDAY, BYMONTHDAY)

    func testAWeekdayMovesWithTheEvent() throws {
        let s = series(["RRULE:FREQ=WEEKLY;BYDAY=MO,WE"], first: "20261005")
        let plan = try Split.plan(s, split: split("20261116"), new: timed("20261117", 14))
        XCTAssertEqual(plan.new, ["RRULE:FREQ=WEEKLY;BYDAY=TU,TH"], "one day later: Tuesday and Thursday")
        let back = try Split.plan(s, split: split("20261116"), new: timed("20261115"))
        XCTAssertEqual(back.new, ["RRULE:FREQ=WEEKLY;BYDAY=SU,TU"], "across the week's edge")
    }

    func testAMonthDayOrOrdinalMovesWithTheEvent() throws {
        let byDate = series(["RRULE:FREQ=MONTHLY;BYMONTHDAY=15"], first: "20260115")
        XCTAssertEqual(try Split.plan(byDate, split: split("20260415"), new: timed("20260417")).new,
                       ["RRULE:FREQ=MONTHLY;BYMONTHDAY=17"])
        let byOrdinal = series(["RRULE:FREQ=MONTHLY;BYDAY=2TU"], first: "20260113")
        XCTAssertEqual(try Split.plan(byOrdinal, split: split("20260414"), new: timed("20260416")).new,
                       ["RRULE:FREQ=MONTHLY;BYDAY=3TH"], "16 April 2026 is the third Thursday")
        let lastFriday = series(["RRULE:FREQ=MONTHLY;BYDAY=-1FR"], first: "20260130")
        XCTAssertNil(try Split.plan(lastFriday, split: split("20260424"), new: nil).new,
                       "a delete needs no new rule")
        XCTAssertEqual(try Split.plan(lastFriday, split: split("20260424"), new: timed("20260430")).new,
                       ["RRULE:FREQ=MONTHLY;BYDAY=-1TH"], "the last Thursday stays a last one")
    }

    func testADayChangeTheRuleCannotTakeIsRefused() {
        let twoDays = series(["RRULE:FREQ=MONTHLY;BYMONTHDAY=1,15"], first: "20260101")
        XCTAssertThrowsError(try Split.plan(twoDays, split: split("20260415"), new: timed("20260416"))) {
            XCTAssertEqual($0 as? Split.Problem, .dayChange)
        }
        // The same rule, same day, new time: fine.
        XCTAssertNoThrow(try Split.plan(twoDays, split: split("20260415"), new: timed("20260415", 11)))
        let weeklyOrdinal = series(["RRULE:FREQ=WEEKLY;BYMONTH=3"], first: "20260302")
        XCTAssertThrowsError(try Split.plan(weeklyOrdinal, split: split("20260309"), new: timed("20260310")))
    }

    /// A daily rule has nothing to move: its new first day carries it.
    func testARuleFromTheStartAloneIsKept() throws {
        let s = series(["RRULE:FREQ=DAILY;INTERVAL=2"], first: "20261201")
        XCTAssertEqual(try Split.plan(s, split: split("20261205"), new: timed("20261206")).new,
                       ["RRULE:FREQ=DAILY;INTERVAL=2"])
    }

    /// Moved before its own day: the old series ends before the new start,
    /// so no day is in both series.
    func testAnEarlierNewStartEndsTheOldSeriesThere() throws {
        let s = series(["RRULE:FREQ=DAILY;COUNT=10"], first: "20261125")
        let plan = try Split.plan(s, split: split("20261201"), new: timed("20261129"))
        XCTAssertEqual(plan.old, ["RRULE:FREQ=DAILY;UNTIL=20261129T075959Z"], "ends before 29 November")
        XCTAssertEqual(plan.new, ["RRULE:FREQ=DAILY;COUNT=6"], "25–28 November stay with the old series")
        XCTAssertThrowsError(try Split.plan(s, split: split("20261201"), new: timed("20261125"))) {
            XCTAssertEqual($0 as? Split.Problem, .dayChange, "the old series would be empty")
        }
    }

    /// An event moved on its own (Monday to Tuesday) and renamed: its day
    /// did not change in this edit, so the rule keeps its weekday.
    func testAnEventMovedOnItsOwnKeepsTheRule() throws {
        let s = series(["RRULE:FREQ=WEEKLY;BYDAY=MO"], first: "20261005")
        var moved = split("20261207")
        moved.currentDay = day("20261208")
        let plan = try Split.plan(s, split: moved, new: timed("20261208"))
        XCTAssertEqual(plan.new, ["RRULE:FREQ=WEEKLY;BYDAY=MO"])
        XCTAssertEqual(try Split.plan(s, split: moved, new: timed("20261209")).new, ["RRULE:FREQ=WEEKLY;BYDAY=TU"],
                       "one more day in this edit: Monday becomes Tuesday")
    }

    // MARK: Exceptions

    /// The series' own EXDATEs after the split, and its deleted instances
    /// (cancelled exceptions), go to the new series at its new time; those
    /// before the split stay with the old one.
    func testDeletedEventsAfterTheSplitStayDeleted() throws {
        let s = series(["RRULE:FREQ=WEEKLY;BYDAY=TU",
                        "EXDATE;TZID=Europe/Rome:20261103T090000,20261208T090000"], first: "20261020")
        let plan = try Split.plan(s, split: split("20261124"), new: timed("20261125", 10),
                                  excluded: [day("20261215"), day("20261110")])
        XCTAssertEqual(plan.old, ["RRULE:FREQ=WEEKLY;BYDAY=TU;UNTIL=20261124T075959Z",
                                  "EXDATE;TZID=Europe/Rome:20261103T090000,20261208T090000"])
        XCTAssertEqual(plan.new, ["RRULE:FREQ=WEEKLY;BYDAY=WE",
                                  "EXDATE;TZID=Europe/Rome:20261209T100000,20261216T100000"],
                       "moved a day later with the series, at its new time")
    }

    func testExcludedDaysOfAnAllDaySeriesAreDates() throws {
        let s = series(["RRULE:FREQ=DAILY", "EXDATE;VALUE=DATE:20261206"], first: "20261201", allDay: true)
        let plan = try Split.plan(s, split: Split.Split(originalStart: at("20261204", 0, in: rome),
                                                        originalDay: day("20261204")),
                                  new: Split.NewStart(day: day("20261204"), clock: nil, zone: rome))
        XCTAssertEqual(plan.new, ["RRULE:FREQ=DAILY", "EXDATE;VALUE=DATE:20261206"])
    }

    func testExdateInUTCIsReadInTheSeriesZone() {
        // 23:30Z on 5 December is 6 December in Rome.
        XCTAssertEqual(Split.exdateDays(["EXDATE:20261205T233000Z"], zone: rome), [day("20261206")])
        XCTAssertEqual(Split.exdateDays(["EXDATE:20261205T233000Z"], zone: newYork), [day("20261205")])
    }

    // MARK: Refusals

    func testTheFirstEventCannotSplitItsSeries() {
        let s = series(["RRULE:FREQ=DAILY"], first: "20261201")
        XCTAssertThrowsError(try Split.plan(s, split: split("20261201"), new: timed("20261201", 10))) {
            XCTAssertEqual($0 as? Split.Problem, .firstOccurrence)
        }
    }

    func testRulesThisCodeDoesNotReadAreRefused() {
        for recurrence in [["RRULE:FREQ=DAILY", "RRULE:FREQ=WEEKLY"],
                           ["RRULE:FREQ=DAILY", "RDATE;VALUE=DATE:20270101"],
                           ["RRULE:FREQ=HOURLY;INTERVAL=4"],
                           ["RRULE:FREQ=DAILY;BYHOUR=9,15"],
                           ["RRULE:FREQ=WEEKLY;COUNT=9223372036854775807"],
                           ["RRULE:FREQ=DAILY;INTERVAL=9223372036854775807;COUNT=3"],
                           ["EXDATE;VALUE=DATE:20270101"]] {
            XCTAssertThrowsError(try Split.plan(series(recurrence, first: "20261201"), split: split("20261205"),
                                                new: timed("20261205")), "\(recurrence)") {
                XCTAssertEqual($0 as? Split.Problem, .unsupported)
            }
        }
        // A part not understood: fine without COUNT or a day change…
        let setPos = series(["RRULE:FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1"], first: "20260130")
        XCTAssertNoThrow(try Split.plan(setPos, split: split("20260227"), new: timed("20260227", 16)))
        // …refused when COUNT must be recounted.
        let counted = series(["RRULE:FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1;COUNT=6"], first: "20260130")
        XCTAssertThrowsError(try Split.plan(counted, split: split("20260227"), new: timed("20260227")))
    }

    // MARK: Expansion

    func testExpansionOfGooglesRules() {
        func days(_ line: String, _ first: String, through last: String) -> [String] {
            Split.expand(Split.Rule(line)!, start: day(first)) { $0 <= self.day(last) }?.map(\.description) ?? []
        }
        XCTAssertEqual(days("RRULE:FREQ=WEEKLY;BYDAY=MO,FR", "20261204", through: "20261214"),
                       ["20261204", "20261207", "20261211", "20261214"])
        XCTAssertEqual(days("RRULE:FREQ=DAILY;INTERVAL=3", "20261230", through: "20270105"),
                       ["20261230", "20270102", "20270105"])
        XCTAssertEqual(days("RRULE:FREQ=MONTHLY;BYDAY=-1FR", "20260130", through: "20260430"),
                       ["20260130", "20260227", "20260327", "20260424"])
        XCTAssertEqual(days("RRULE:FREQ=YEARLY;BYMONTH=6;BYMONTHDAY=1", "20260601", through: "20280601"),
                       ["20260601", "20270601", "20280601"])
        // WKST changes which week a day belongs to with INTERVAL=2.
        XCTAssertEqual(days("RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU;WKST=MO", "19970805", through: "19970831"),
                       ["19970805", "19970810", "19970819", "19970824"], "RFC 5545's own example")
        XCTAssertEqual(days("RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU;WKST=SU", "19970805", through: "19970831"),
                       ["19970805", "19970817", "19970819", "19970831"], "RFC 5545's own example")
    }

    func testRuleLinesKeepTheirParts() {
        var rule = Split.Rule("RRULE:FREQ=WEEKLY;WKST=SU;BYDAY=MO")!
        XCTAssertEqual(rule.weekStart, 0)
        rule["UNTIL"] = "20261231"
        rule["WKST"] = nil
        XCTAssertEqual(rule.line, "RRULE:FREQ=WEEKLY;BYDAY=MO;UNTIL=20261231")
        XCTAssertNil(Split.Rule("EXDATE:20261231"))
        XCTAssertNil(Split.Rule("RRULE:BYDAY=MO"), "no FREQ")
        XCTAssertEqual(Split.utc(at("20261208", 9, in: rome)), "20261208T080000Z")
        XCTAssertEqual(Split.parseUTC("20261208T080000Z"), at("20261208", 8, in: utc))
    }
}
