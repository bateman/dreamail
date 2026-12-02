import XCTest

/// The panel's demo calendars come through the real `CalendarIntegration`,
/// `CalendarClient` and cache, with a fake transport and an in-memory
/// database: no network, never the app's database.
@MainActor
final class CalendarPanelDemoTests: XCTestCase {
    private var rome: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        return calendar
    }

    private let accounts = [CalendarPanelDemo.you, CalendarPanelDemo.zoe]

    func testDemoDayThroughTheFakeTransport() async throws {
        let zone = TimeZone(identifier: "Europe/Rome")!
        let integration = CalendarPanelDemo.makeIntegration(zone: zone)
        let now = rome.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 12))!
        await integration.panelRefresh(accountIds: accounts,
                                       window: CalendarPanelStore.window(around: now, calendar: rome),
                                       zone: zone)
        XCTAssertTrue(integration.panelFailures.isEmpty, "\(integration.panelFailures)")
        let all = await integration.panelCalendars(accountIds: accounts)
        // Google's `selected` is the picker's default.
        XCTAssertEqual(all.filter { !$0.shown }.map(\.calendarId), ["side@example.com"])

        // Unified: the team calendar once, under Zoe (writer over reader).
        let unified = CalendarPanelMerge.visible(all, accountOrder: accounts, scope: nil)
        XCTAssertEqual(unified.filter { $0.calendarId == "team@example.com" }.map(\.accountId),
                       [CalendarPanelDemo.zoe])
        let day = CalendarDayLayout.day(containing: now, calendar: rome)
        let records = await integration.panelEvents(in: day, calendars: unified)
        let titles = records.map(\.title)
        XCTAssertEqual(titles.filter { $0 == "Team sync" }.count, 1)
        XCTAssertTrue(titles.contains("1:1 with Zoe"))
        XCTAssertTrue(titles.contains("Busy"), "the free/busy room")
        XCTAssertFalse(titles.contains("Side project"), "not shown by default")
        let review = try XCTUnwrap(records.first { $0.title == "Design review" })
        XCTAssertEqual(review.colorHex, "#d50000", "the event's colorId")
        XCTAssertEqual(review.selfResponse, "needsAction")
        XCTAssertNotNil(CalendarPanelLinks.meetJoin(hangoutLink: review.hangoutLink,
                                                    entryPoints: review.entryPointList))

        // One account's view: only its calendars.
        let mine = CalendarPanelMerge.visible(all, accountOrder: accounts, scope: CalendarPanelDemo.you)
        let own = await integration.panelEvents(in: day, calendars: mine)
        XCTAssertFalse(own.contains { $0.title == "1:1 with Zoe" })
        XCTAssertTrue(own.contains { $0.title == "Team sync" })
        XCTAssertTrue(own.allSatisfy { $0.accountId == CalendarPanelDemo.you })
    }

    func testFakeTransportAnswersOnlyItsCalls() async throws {
        let transport = CalendarPanelDemo.transport(zone: .current)
        let other = URLRequest(url: try CalendarClient.url(path: "/calendars/x/events/y", query: [:]))
        let (_, response) = try await transport.data(other)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 404)
        var list = URLRequest(url: try CalendarClient.url(path: "/users/me/calendarList", query: [:]))
        list.setValue("Bearer demo:\(CalendarPanelDemo.you)", forHTTPHeaderField: "Authorization")
        let (data, ok) = try await transport.data(list)
        XCTAssertEqual((ok as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(try CalendarClient.decode(GCalendarList.self, data).items?.count, 4)
    }

    /// The panel's code logs nothing and writes no file (DEC-113): event
    /// titles and times stay on screen.
    func testPanelCodeHasNoLoggingOrFileWrites() throws {
        for path in ["Sources/DreaMail/Calendar/CalendarDayLayout.swift",
                     "Sources/DreaMail/Calendar/CalendarPanelDemo.swift",
                     "Sources/DreaMail/Calendar/CalendarPanelStore.swift",
                     "Sources/DreaMail/Calendar/CalendarPanelSync.swift",
                     "Sources/DreaMail/Calendar/CalendarPanelEdit.swift",
                     "Sources/DreaMail/UI/CalendarEventPopover.swift",
                     "Sources/DreaMail/UI/CalendarEventEditor.swift",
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
