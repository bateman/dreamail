import XCTest

final class SendScheduleTests: XCTestCase {

    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    // Friday 2026-07-03, 10:15.
    private var friday: Date { date(2026, 7, 3, 10, 15) }

    func testTomorrowMorningIs8AMNextDay() {
        XCTAssertEqual(SendSchedule.tomorrowMorning.date(after: friday, calendar: cal),
                       date(2026, 7, 4, 8, 0))
    }

    func testTomorrowAfternoonIs1PMNextDay() {
        XCTAssertEqual(SendSchedule.tomorrowAfternoon.date(after: friday, calendar: cal),
                       date(2026, 7, 4, 13, 0))
    }

    func testMondayMorningFromFriday() {
        XCTAssertEqual(SendSchedule.mondayMorning.date(after: friday, calendar: cal),
                       date(2026, 7, 6, 8, 0))
    }

    /// From a Monday, "Monday morning" means NEXT Monday, never today.
    func testMondayMorningFromMondayIsAWeekOut() {
        let monday = date(2026, 7, 6, 9, 0)
        XCTAssertEqual(SendSchedule.mondayMorning.date(after: monday, calendar: cal),
                       date(2026, 7, 13, 8, 0))
    }

    /// Late-night scheduling still lands on the calendar next day.
    func testTomorrowMorningAcrossMonthBoundary() {
        let endOfMonth = date(2026, 7, 31, 23, 30)
        XCTAssertEqual(SendSchedule.tomorrowMorning.date(after: endOfMonth, calendar: cal),
                       date(2026, 8, 1, 8, 0))
    }

    // MARK: Schedule send menu and Pick date & time

    /// A weekday evening (the owner's Gmail screenshot): the three rows.
    func testPresetsOnAWeekdayAreGmailsThreeRows() {
        let wednesday = date(2026, 12, 9, 21, 16)
        let rows = SendSchedule.presets(after: wednesday, calendar: cal)
        XCTAssertEqual(rows.map(\.preset), [.tomorrowMorning, .tomorrowAfternoon, .mondayMorning])
        XCTAssertEqual(rows.map(\.date), [date(2026, 12, 10, 8), date(2026, 12, 10, 13), date(2026, 12, 14, 8)])
    }

    /// Saturday: Monday is two days out, all three rows stay.
    func testPresetsOnSaturdayKeepMondayMorning() {
        let rows = SendSchedule.presets(after: date(2026, 12, 12, 10), calendar: cal)
        XCTAssertEqual(rows.map(\.preset), [.tomorrowMorning, .tomorrowAfternoon, .mondayMorning])
    }

    /// Sunday: "Monday morning" is tomorrow morning, shown once.
    func testPresetsOnSundayDropTheDuplicateMonday() {
        let rows = SendSchedule.presets(after: date(2026, 12, 13, 10), calendar: cal)
        XCTAssertEqual(rows.map(\.preset), [.tomorrowMorning, .tomorrowAfternoon])
        XCTAssertEqual(rows.first?.date, date(2026, 12, 14, 8))
    }

    /// Presets follow the given calendar's zone: 8:00 there, not in UTC.
    func testPresetsUseTheCalendarsTimeZone() {
        var rome = Calendar(identifier: .gregorian)
        rome.timeZone = TimeZone(identifier: "Europe/Rome")!
        let now = rome.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 23, minute: 30))!
        let morning = SendSchedule.presets(after: now, calendar: rome)[0].date
        XCTAssertEqual(rome.dateComponents([.day, .hour, .minute], from: morning),
                       DateComponents(day: 10, hour: 8, minute: 0))
        // 07:00 UTC in winter.
        XCTAssertEqual(cal.component(.hour, from: morning), 7)
    }

    func testTimeZoneNameStandardAndSummer() {
        let rome = TimeZone(identifier: "Europe/Rome")!
        let en = Locale(identifier: "en_US")
        XCTAssertEqual(SendSchedule.timeZoneName(rome, at: date(2026, 12, 9), locale: en),
                       "Central European Standard Time")
        XCTAssertEqual(SendSchedule.timeZoneName(rome, at: date(2026, 7, 9), locale: en),
                       "Central European Summer Time")
    }

    /// The dialog opens on now, to the minute; that minute is still allowed,
    /// the one before it is refused.
    func testPickDefaultAndPastTimesRefused() {
        let now = date(2026, 12, 9, 21, 16).addingTimeInterval(42)
        let start = SendSchedule.pickDefault(now: now, calendar: cal)
        XCTAssertEqual(start, date(2026, 12, 9, 21, 16))
        XCTAssertTrue(SendSchedule.isSchedulable(start, now: now, calendar: cal))
        XCTAssertTrue(SendSchedule.isSchedulable(date(2026, 12, 10, 8), now: now, calendar: cal))
        XCTAssertFalse(SendSchedule.isSchedulable(date(2026, 12, 9, 21, 15), now: now, calendar: cal))
        XCTAssertFalse(SendSchedule.isSchedulable(date(2026, 12, 8, 23, 0), now: now, calendar: cal))
    }

    /// The fields round-trip and combine into one moment.
    func testDateAndTimeFieldsRoundTripAndCombine() {
        let picked = date(2026, 12, 24, 9, 5)
        let dateField = SendSchedule.dateFieldFormatter(cal)
        let timeField = SendSchedule.timeFieldFormatter(cal)
        let day = dateField.date(from: dateField.string(from: picked))
        let time = timeField.date(from: timeField.string(from: picked))
        XCTAssertNotNil(day)
        XCTAssertNotNil(time)
        XCTAssertEqual(SendSchedule.combine(day: day!, time: time!, calendar: cal), picked)
        XCTAssertNil(dateField.date(from: "not a date"))
    }

    func testDescribeTodayAndTomorrow() {
        let now = friday
        XCTAssertTrue(SendSchedule.describe(date(2026, 7, 3, 17, 0), relativeTo: now, calendar: cal)
            .hasPrefix("today at "))
        XCTAssertTrue(SendSchedule.describe(date(2026, 7, 4, 8, 0), relativeTo: now, calendar: cal)
            .hasPrefix("tomorrow at "))
        // Further out: named day, no "today"/"tomorrow".
        let monday = SendSchedule.describe(date(2026, 7, 6, 8, 0), relativeTo: now, calendar: cal)
        XCTAssertTrue(monday.contains("at "))
        XCTAssertFalse(monday.hasPrefix("today"))
        XCTAssertFalse(monday.hasPrefix("tomorrow"))
    }
}
