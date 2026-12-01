import XCTest

/// The panel's day view: hour rows by calendar arithmetic (23 or 25 on DST
/// days), positions, and overlap packing (§10.1).
final class CalendarDayLayoutTests: XCTestCase {
    private typealias Layout = CalendarDayLayout

    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0,
                      in calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func event(_ id: String, _ start: Date, _ end: Date, allDay: Bool = false) -> CalendarDayEvent {
        CalendarDayEvent(id: id, title: id, start: start, end: end, isAllDay: allDay,
                         colorHex: "#039be5", calendarName: "Work")
    }

    // MARK: Hour rows

    func testOrdinaryDayHas24Rows() {
        let rome = calendar("Europe/Rome")
        let day = Layout.day(containing: date(2026, 12, 1, 15, in: rome), calendar: rome)
        XCTAssertEqual(day.start, date(2026, 12, 1, in: rome))
        XCTAssertEqual(Layout.hourStarts(of: day).count, 24)
        XCTAssertEqual(Layout.height(of: day), 24 * Layout.hourHeight)
    }

    func testDSTDaysHave23And25Rows() {
        let rome = calendar("Europe/Rome")
        let spring = Layout.day(containing: date(2026, 3, 29, 12, in: rome), calendar: rome)
        XCTAssertEqual(Layout.hourStarts(of: spring).count, 23)
        let autumn = Layout.day(containing: date(2026, 10, 25, 12, in: rome), calendar: rome)
        XCTAssertEqual(Layout.hourStarts(of: autumn).count, 25)
        let newYork = calendar("America/New_York")
        let usSpring = Layout.day(containing: date(2026, 3, 8, 12, in: newYork), calendar: newYork)
        XCTAssertEqual(Layout.hourStarts(of: usSpring).count, 23)
        // The labels skip and repeat the changed hour.
        let labels = Layout.hourStarts(of: spring).map { rome.component(.hour, from: $0) }
        XCTAssertEqual(Array(labels.prefix(4)), [0, 1, 3, 4])
        let autumnLabels = Layout.hourStarts(of: autumn).map { rome.component(.hour, from: $0) }
        XCTAssertEqual(Array(autumnLabels.prefix(5)), [0, 1, 2, 2, 3])
    }

    func testPositionIsTimeElapsedSinceMidnight() {
        let rome = calendar("Europe/Rome")
        let ordinary = Layout.day(containing: date(2026, 12, 1, in: rome), calendar: rome)
        XCTAssertEqual(Layout.offset(of: date(2026, 12, 1, 10, in: rome), in: ordinary),
                       10 * Layout.hourHeight)
        // 10:00 on the spring-forward day is nine hours after midnight…
        let spring = Layout.day(containing: date(2026, 3, 29, in: rome), calendar: rome)
        XCTAssertEqual(Layout.offset(of: date(2026, 3, 29, 10, in: rome), in: spring),
                       9 * Layout.hourHeight)
        // …and eleven on the fall-back day.
        let autumn = Layout.day(containing: date(2026, 10, 25, in: rome), calendar: rome)
        XCTAssertEqual(Layout.offset(of: date(2026, 10, 25, 10, in: rome), in: autumn),
                       11 * Layout.hourHeight)
        // Clamped to the day.
        XCTAssertEqual(Layout.offset(of: date(2026, 11, 30, 23, in: rome), in: ordinary), 0)
        XCTAssertEqual(Layout.offset(of: date(2026, 12, 2, 3, in: rome), in: ordinary),
                       24 * Layout.hourHeight)
    }

    func testOpensScrolledToNowOrEight() {
        let rome = calendar("Europe/Rome")
        let today = Layout.day(containing: date(2026, 12, 1, in: rome), calendar: rome)
        XCTAssertEqual(Layout.initialScrollRow(day: today, now: date(2026, 12, 1, 14, 32, in: rome),
                                               calendar: rome), 13)
        XCTAssertEqual(Layout.initialScrollRow(day: today, now: date(2026, 12, 1, 0, 10, in: rome),
                                               calendar: rome), 0)
        // Another day: 8 o'clock, which is row 7 on the spring-forward day.
        XCTAssertEqual(Layout.initialScrollRow(day: today, now: date(2026, 12, 2, 9, in: rome),
                                               calendar: rome), 8)
        let spring = Layout.day(containing: date(2026, 3, 29, in: rome), calendar: rome)
        XCTAssertEqual(Layout.initialScrollRow(day: spring, now: date(2026, 12, 2, 9, in: rome),
                                               calendar: rome), 7)
    }

    // MARK: Packing

    func testEventsApartTakeTheFullWidth() {
        let rome = calendar("Europe/Rome")
        let day = Layout.day(containing: date(2026, 12, 1, in: rome), calendar: rome)
        let placed = Layout.layout([
            event("a", date(2026, 12, 1, 9, in: rome), date(2026, 12, 1, 10, in: rome)),
            // Back to back: no overlap.
            event("b", date(2026, 12, 1, 10, in: rome), date(2026, 12, 1, 11, in: rome)),
        ], on: day)
        XCTAssertEqual(placed.map(\.columns), [1, 1])
        XCTAssertEqual(placed.map(\.span), [1, 1])
        XCTAssertEqual(placed[0].top, 9 * Layout.hourHeight)
        XCTAssertEqual(placed[0].height, Layout.hourHeight)
    }

    func testThreeAtOnceShareThreeColumns() {
        let rome = calendar("Europe/Rome")
        let day = Layout.day(containing: date(2026, 12, 1, in: rome), calendar: rome)
        let placed = Layout.layout([
            event("sync", date(2026, 12, 1, 10, in: rome), date(2026, 12, 1, 11, in: rome)),
            event("review", date(2026, 12, 1, 10, in: rome), date(2026, 12, 1, 11, 30, in: rome)),
            event("lunch", date(2026, 12, 1, 10, 30, in: rome), date(2026, 12, 1, 12, in: rome)),
        ], on: day)
        let byId = Dictionary(uniqueKeysWithValues: placed.map { ($0.event.id, $0) })
        XCTAssertEqual(placed.map(\.columns), [3, 3, 3])
        // Same start: the longer goes first.
        XCTAssertEqual(byId["review"]?.column, 0)
        XCTAssertEqual(byId["sync"]?.column, 1)
        XCTAssertEqual(byId["lunch"]?.column, 2)
        XCTAssertEqual(byId["lunch"]?.x ?? 0, 2.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(byId["lunch"]?.width ?? 0, 1.0 / 3.0, accuracy: 0.0001)
    }

    func testAnEventWidensIntoFreeColumns() {
        let rome = calendar("Europe/Rome")
        let day = Layout.day(containing: date(2026, 12, 1, in: rome), calendar: rome)
        let placed = Layout.layout([
            event("a", date(2026, 12, 1, 9, in: rome), date(2026, 12, 1, 11, in: rome)),
            event("b", date(2026, 12, 1, 9, in: rome), date(2026, 12, 1, 10, in: rome)),
            event("c", date(2026, 12, 1, 9, in: rome), date(2026, 12, 1, 9, 30, in: rome)),
            // Column 1 is free again at 10:00, and column 2 next to it too.
            event("d", date(2026, 12, 1, 10, in: rome), date(2026, 12, 1, 11, in: rome)),
        ], on: day)
        let byId = Dictionary(uniqueKeysWithValues: placed.map { ($0.event.id, $0) })
        XCTAssertEqual(byId["d"]?.column, 1)
        XCTAssertEqual(byId["d"]?.columns, 3)
        XCTAssertEqual(byId["d"]?.span, 2)
        XCTAssertEqual(byId["a"]?.span, 1)
        XCTAssertEqual(byId["c"]?.span, 1)
    }

    func testOverlapIsTransitive() {
        let rome = calendar("Europe/Rome")
        let day = Layout.day(containing: date(2026, 12, 1, in: rome), calendar: rome)
        let placed = Layout.layout([
            event("a", date(2026, 12, 1, 9, in: rome), date(2026, 12, 1, 10, in: rome)),
            event("b", date(2026, 12, 1, 9, 30, in: rome), date(2026, 12, 1, 10, 30, in: rome)),
            // Overlaps b only: same group, a's column again.
            event("c", date(2026, 12, 1, 10, 15, in: rome), date(2026, 12, 1, 11, in: rome)),
            event("e", date(2026, 12, 1, 12, in: rome), date(2026, 12, 1, 13, in: rome)),
        ], on: day)
        let byId = Dictionary(uniqueKeysWithValues: placed.map { ($0.event.id, $0) })
        XCTAssertEqual(byId["a"]?.columns, 2)
        XCTAssertEqual(byId["c"]?.columns, 2)
        XCTAssertEqual(byId["c"]?.column, 0)
        XCTAssertEqual(byId["e"]?.columns, 1)
    }

    func testShortEventsAreDrawnHalfAnHour() {
        let rome = calendar("Europe/Rome")
        let day = Layout.day(containing: date(2026, 12, 1, in: rome), calendar: rome)
        let placed = Layout.layout([
            event("standup", date(2026, 12, 1, 9, in: rome), date(2026, 12, 1, 9, 15, in: rome)),
            // Starts after the stand-up ends, but inside its drawn half hour.
            event("next", date(2026, 12, 1, 9, 20, in: rome), date(2026, 12, 1, 10, in: rome)),
            event("zero", date(2026, 12, 1, 15, in: rome), date(2026, 12, 1, 15, in: rome)),
        ], on: day)
        let byId = Dictionary(uniqueKeysWithValues: placed.map { ($0.event.id, $0) })
        XCTAssertEqual(byId["standup"]?.height, Layout.hourHeight / 2)
        XCTAssertEqual(byId["standup"]?.isShort, true)
        XCTAssertEqual(byId["next"]?.isShort, false)
        XCTAssertEqual(byId["standup"]?.columns, 2)
        XCTAssertEqual(byId["zero"]?.height, Layout.hourHeight / 2)
    }

    func testEventsCrossingMidnightAreClipped() {
        let rome = calendar("Europe/Rome")
        let day = Layout.day(containing: date(2026, 12, 1, in: rome), calendar: rome)
        let placed = Layout.layout([
            event("late", date(2026, 12, 1, 22, in: rome), date(2026, 12, 2, 2, in: rome)),
            event("early", date(2026, 11, 30, 23, in: rome), date(2026, 12, 1, 1, in: rome)),
            event("other", date(2026, 12, 2, 9, in: rome), date(2026, 12, 2, 10, in: rome)),
        ], on: day)
        let byId = Dictionary(uniqueKeysWithValues: placed.map { ($0.event.id, $0) })
        XCTAssertNil(byId["other"])
        XCTAssertEqual(byId["late"]?.top, 22 * Layout.hourHeight)
        XCTAssertEqual(byId["late"]?.height, 2 * Layout.hourHeight)
        XCTAssertEqual(byId["early"]?.top, 0)
        XCTAssertEqual(byId["early"]?.height, Layout.hourHeight)
    }

    func testPackingOnDSTDays() {
        let rome = calendar("Europe/Rome")
        // Fall back: 2:00 to 3:00 happens twice. An event over the change
        // (1:30 to 3:30 local) lasts three hours.
        let autumn = Layout.day(containing: date(2026, 10, 25, in: rome), calendar: rome)
        let longStart = date(2026, 10, 25, 1, 30, in: rome)
        let overChange = event("night", longStart, longStart.addingTimeInterval(3 * 3_600))
        let morning = event("morning", date(2026, 10, 25, 9, in: rome), date(2026, 10, 25, 10, in: rome))
        let placed = Layout.layout([overChange, morning], on: autumn)
        let byId = Dictionary(uniqueKeysWithValues: placed.map { ($0.event.id, $0) })
        XCTAssertEqual(byId["night"]?.top, 1.5 * Layout.hourHeight)
        XCTAssertEqual(byId["night"]?.height, 3 * Layout.hourHeight)
        XCTAssertEqual(byId["morning"]?.top, 10 * Layout.hourHeight)
        // Spring forward: an event from 1:30 to 3:30 local lasts one hour
        // and overlaps one from 3:00.
        let spring = Layout.day(containing: date(2026, 3, 29, in: rome), calendar: rome)
        let skip = event("skip", date(2026, 3, 29, 1, 30, in: rome), date(2026, 3, 29, 3, 30, in: rome))
        let three = event("three", date(2026, 3, 29, 3, in: rome), date(2026, 3, 29, 4, in: rome))
        let packed = Layout.layout([skip, three], on: spring)
        let springById = Dictionary(uniqueKeysWithValues: packed.map { ($0.event.id, $0) })
        XCTAssertEqual(springById["skip"]?.height, Layout.hourHeight)
        XCTAssertEqual(springById["skip"]?.columns, 2)
        XCTAssertEqual(springById["three"]?.top, 2 * Layout.hourHeight)
        // The day's last event ends at the 23-hour mark.
        let late = event("late", date(2026, 3, 29, 23, in: rome), date(2026, 3, 30, 0, in: rome))
        XCTAssertEqual(Layout.layout([late], on: spring).first.map { $0.top + $0.height },
                       Layout.height(of: spring))
    }

    func testAllDayEventsShowOnEveryDayTheyCover() {
        let rome = calendar("Europe/Rome")
        let trip = event("trip", date(2026, 11, 30, in: rome), date(2026, 12, 3, in: rome), allDay: true)
        let single = event("holiday", date(2026, 12, 1, in: rome), date(2026, 12, 2, in: rome), allDay: true)
        let timed = event("timed", date(2026, 12, 1, 9, in: rome), date(2026, 12, 1, 10, in: rome))
        let dec1 = Layout.day(containing: date(2026, 12, 1, in: rome), calendar: rome)
        XCTAssertEqual(Layout.allDayEvents([single, timed, trip], on: dec1).map(\.id), ["trip", "holiday"])
        let dec2 = Layout.day(containing: date(2026, 12, 2, in: rome), calendar: rome)
        XCTAssertEqual(Layout.allDayEvents([single, trip], on: dec2).map(\.id), ["trip"])
        // End exclusive.
        let dec3 = Layout.day(containing: date(2026, 12, 3, in: rome), calendar: rome)
        XCTAssertTrue(Layout.allDayEvents([trip], on: dec3).isEmpty)
        // All-day events never go in the hour grid.
        XCTAssertEqual(Layout.layout([trip, timed], on: dec1).map(\.event.id), ["timed"])
    }

    // MARK: Labels

    func testZoneLabel() {
        let winter = date(2026, 12, 1, in: calendar("UTC"))
        let summer = date(2026, 7, 1, in: calendar("UTC"))
        XCTAssertEqual(Layout.zoneLabel(TimeZone(identifier: "Europe/Rome")!, at: winter), "GMT+01")
        XCTAssertEqual(Layout.zoneLabel(TimeZone(identifier: "Europe/Rome")!, at: summer), "GMT+02")
        XCTAssertEqual(Layout.zoneLabel(TimeZone(identifier: "America/New_York")!, at: winter), "GMT-05")
        XCTAssertEqual(Layout.zoneLabel(TimeZone(identifier: "Asia/Kolkata")!, at: winter), "GMT+05:30")
        XCTAssertEqual(Layout.zoneLabel(TimeZone(identifier: "UTC")!, at: winter), "GMT+00")
    }

    func testDateAndHourLabels() {
        let rome = calendar("Europe/Rome")
        let day = Layout.day(containing: date(2026, 12, 1, in: rome), calendar: rome)
        let locale = Locale(identifier: "en_GB")
        // ICU's spacing varies by release: compare the words.
        func words(_ text: String) -> [String] {
            text.components(separatedBy: CharacterSet.whitespaces.union(.punctuationCharacters))
                .filter { !$0.isEmpty }
        }
        XCTAssertEqual(words(Layout.dateLabel(day, calendar: rome, locale: locale)),
                       ["Tuesday", "1", "December"])
        XCTAssertEqual(Layout.hourLabel(date(2026, 12, 1, 9, in: rome), calendar: rome, locale: locale), "09")
        XCTAssertEqual(words(Layout.hourLabel(date(2026, 12, 1, 15, in: rome), calendar: rome,
                                              locale: Locale(identifier: "en_US"))), ["3", "PM"])
    }
}
