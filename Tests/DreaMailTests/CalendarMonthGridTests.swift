import XCTest

/// The date picker's month grid: the first weekday from the calendar (the
/// user's locale), the days of the adjacent months, 5 or 6 rows.
final class CalendarMonthGridTests: XCTestCase {
    private typealias Grid = CalendarMonthGrid

    private func calendar(firstWeekday: Int, locale: String = "en_GB") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: locale)
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, in calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func days(_ week: [Grid.Cell], _ calendar: Calendar) -> [Int] {
        week.map { calendar.component(.day, from: $0.start) }
    }

    func testMondayFirstDecember2026() {
        let c = calendar(firstWeekday: 2)
        let weeks = Grid.weeks(containing: date(2026, 12, 2, in: c), calendar: c)
        XCTAssertEqual(weeks.count, 5)
        XCTAssertTrue(weeks.allSatisfy { $0.count == 7 })
        // 1 December 2026 is a Tuesday: Monday 30 November leads.
        XCTAssertEqual(days(weeks[0], c), [30, 1, 2, 3, 4, 5, 6])
        XCTAssertEqual(weeks[0].map(\.inMonth), [false, true, true, true, true, true, true])
        // 31 December is a Thursday: 1, 2 and 3 January trail.
        XCTAssertEqual(days(weeks[4], c), [28, 29, 30, 31, 1, 2, 3])
        XCTAssertEqual(weeks[4].map(\.inMonth), [true, true, true, true, false, false, false])
    }

    func testSundayFirstShiftsTheLeadAndTheInitials() {
        let c = calendar(firstWeekday: 1)
        let weeks = Grid.weeks(containing: date(2026, 12, 2, in: c), calendar: c)
        XCTAssertEqual(days(weeks[0], c), [29, 30, 1, 2, 3, 4, 5])
        XCTAssertEqual(Grid.weekdayInitials(calendar: c).first, "S")
        let monday = calendar(firstWeekday: 2)
        XCTAssertEqual(Grid.weekdayInitials(calendar: monday), ["M", "T", "W", "T", "F", "S", "S"])
    }

    func testFirstWeekdayFollowsTheLocale() {
        var us = Calendar(identifier: .gregorian)
        us.locale = Locale(identifier: "en_US")
        var italy = Calendar(identifier: .gregorian)
        italy.locale = Locale(identifier: "it_IT")
        XCTAssertEqual(us.firstWeekday, 1)
        XCTAssertEqual(italy.firstWeekday, 2)
        XCTAssertNotEqual(Grid.weekdayInitials(calendar: us), Grid.weekdayInitials(calendar: italy))
    }

    func testSixRowsWhenTheMonthNeedsThem() {
        // 1 August 2026 is a Saturday: 6 leading days + 31 = 37 cells.
        let c = calendar(firstWeekday: 1)
        let weeks = Grid.weeks(containing: date(2026, 8, 15, in: c), calendar: c)
        XCTAssertEqual(weeks.count, 6)
        XCTAssertEqual(days(weeks[0], c), [26, 27, 28, 29, 30, 31, 1])
        XCTAssertEqual(weeks.flatMap { $0 }.filter(\.inMonth).count, 31)
    }

    func testAShortMonthStillHasFiveRows() {
        // February 2026 starts on a Sunday and has 28 days: four rows, padded to five.
        let c = calendar(firstWeekday: 1)
        let weeks = Grid.weeks(containing: date(2026, 2, 10, in: c), calendar: c)
        XCTAssertEqual(weeks.count, 5)
        XCTAssertEqual(weeks[4].map(\.inMonth), Array(repeating: false, count: 7))
        XCTAssertEqual(days(weeks[4], c), [1, 2, 3, 4, 5, 6, 7])
    }

    func testDaysAreConsecutiveStartsOfDay() {
        let c = calendar(firstWeekday: 2)
        let cells = Grid.weeks(containing: date(2026, 3, 20, in: c), calendar: c).flatMap { $0 }
        for (a, b) in zip(cells, cells.dropFirst()) {
            XCTAssertEqual(c.dateComponents([.day], from: a.start, to: b.start).day, 1)
            XCTAssertEqual(a.start, c.startOfDay(for: a.start))
        }
    }

    func testMonthStepsAndLabels() {
        let c = calendar(firstWeekday: 2)
        let day = date(2026, 12, 31, in: c)
        XCTAssertEqual(c.dateComponents([.year, .month, .day], from: Grid.month(1, from: day, calendar: c)),
                       DateComponents(year: 2027, month: 1, day: 1))
        XCTAssertEqual(c.dateComponents([.month], from: Grid.month(-1, from: day, calendar: c)).month, 11)
        let locale = Locale(identifier: "en_GB")
        func words(_ text: String) -> [String] {
            text.components(separatedBy: CharacterSet.whitespaces.union(.punctuationCharacters))
                .filter { !$0.isEmpty }
        }
        let wed = date(2026, 12, 2, in: c)
        XCTAssertEqual(words(Grid.shortDate(wed, calendar: c, locale: locale)), ["Wed", "2", "Dec"])
        XCTAssertEqual(words(Grid.fullDate(wed, calendar: c, locale: locale)),
                       ["Wednesday", "2", "December", "2026"])
        XCTAssertEqual(words(Grid.title(of: wed, calendar: c, locale: locale)), ["December", "2026"])
        XCTAssertEqual(Grid.key(wed, calendar: c), "2026-12-02")
    }
}
