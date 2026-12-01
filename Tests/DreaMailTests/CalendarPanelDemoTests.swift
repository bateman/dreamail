import XCTest

/// The panel's demo calendars come through the real `CalendarClient` and a
/// fake transport: no network, and only with the demo inbox.
final class CalendarPanelDemoTests: XCTestCase {
    private var rome: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        return calendar
    }

    func testDemoDayThroughTheFakeTransport() async throws {
        let zone = TimeZone(identifier: "Europe/Rome")!
        let day = CalendarDayLayout.day(
            containing: rome.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 12))!,
            calendar: rome)
        let events = try await CalendarPanelDemo.events(on: day, zone: zone)
        XCTAssertEqual(Set(events.map(\.calendarName)), ["You", "Team", "Holidays"])
        let timed = CalendarDayLayout.layout(events, on: day)
        XCTAssertEqual(timed.count, 7)
        // Three at once at 10:00.
        XCTAssertEqual(Set(timed.filter { $0.columns == 3 }.map(\.event.title)),
                       ["Design review", "Team sync", "Lunch & learn"])
        let allDay = CalendarDayLayout.allDayEvents(events, on: day).map(\.title)
        XCTAssertEqual(Set(allDay), ["Trip to Lisbon", "Team offsite planning", "Example Day"])
        XCTAssertTrue(events.allSatisfy { LabelRGB(hexString: $0.colorHex) != nil })
    }

    func testOnlyTheDemoHasEvents() async {
        let day = CalendarDayLayout.day(containing: Date(), calendar: .current)
        let none = await CalendarPanelSource.events(on: day, demo: false)
        XCTAssertTrue(none.isEmpty)
        let demo = await CalendarPanelSource.events(on: day, demo: true)
        XCTAssertFalse(demo.isEmpty)
    }

    func testFakeTransportAnswersOnlyItsTwoCalls() async throws {
        let transport = CalendarPanelDemo.transport(zone: .current)
        let other = URLRequest(url: try CalendarClient.url(path: "/freeBusy", query: [:]))
        let (_, response) = try await transport.data(other)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 404)
        let list = URLRequest(url: try CalendarClient.url(path: "/users/me/calendarList", query: [:]))
        let (data, ok) = try await transport.data(list)
        XCTAssertEqual((ok as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(try CalendarClient.decode(GCalendarList.self, data).items?.count, 3)
    }

    /// The panel's code logs nothing and writes no file (DEC-113): event
    /// titles and times stay on screen.
    func testPanelCodeHasNoLoggingOrFileWrites() throws {
        for path in ["Sources/DreaMail/Calendar/CalendarDayLayout.swift",
                     "Sources/DreaMail/Calendar/CalendarPanelDemo.swift",
                     "Sources/DreaMail/Support/CalendarPanelLayout.swift",
                     "Sources/DreaMail/UI/CalendarPanelView.swift",
                     "Sources/DreaMail/UI/SplitColumns.swift"] {
            let source = try ForkIdentityTests.repoFile(path)
            for forbidden in ["NSLog", "os_log", "Logger(", "print(", "DiagnosticLog", "PerfMetrics",
                              ".write(to:", "FileManager", "createFile", "URLSession"] {
                XCTAssertFalse(source.contains(forbidden), "\(forbidden) in \(path)")
            }
        }
    }

    /// With `DREAMAIL_CALENDAR` off there is no button, no panel and no
    /// shortcut: every place that shows them is behind the switch.
    func testPanelIsReachedOnlyBehindTheSwitch() throws {
        let gated = ["Sources/DreaMail/UI/ContentView.swift",
                     "Sources/DreaMail/App/DreaMailApp.swift"]
        for path in gated {
            let lines = try ForkIdentityTests.repoFile(path).components(separatedBy: "\n")
            for (index, line) in lines.enumerated()
            where line.contains("CalendarPanelButton()") || line.contains("CalendarPanelView(")
                || line.contains("SplitColumnsLocator(")
                || line.contains("CalendarTitlebarButton(") {
                // The gate, or the gated `calendarColumn` that calls the
                // panel's builder, sits just above.
                let context = lines[max(0, index - 60)...index].joined(separator: "\n")
                XCTAssertTrue(context.contains("CalendarFeatures.isEnabled"),
                              "\(path):\(index + 1) is not behind CalendarFeatures.isEnabled")
            }
        }
    }
}
