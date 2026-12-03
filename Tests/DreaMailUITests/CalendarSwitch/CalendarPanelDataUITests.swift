import XCTest

/// The Calendar side panel's read-only data (PR 2 of the plan), with the
/// demo's calendars: a fake transport and an in-memory cache, never the
/// network. Needs `DREAMAIL_CALENDAR=YES`: CI's Calendar UI job only.
///
/// - The unified view merges both demo accounts, the shared team calendar
///   once; one account's view shows only its own calendars.
/// - The picker follows Google's `selected` and shows a calendar on a click.
/// - The popover shows time, place, Join, guests and "Open in Google
///   Calendar".
final class CalendarPanelDataUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_SECOND_ACCOUNT"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-showUnifiedInbox", "YES"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// The launch arguments never set `calendarPanelShown`: an argument
    /// overrides what the button writes, and the button could not open it.
    private func open(_ app: XCUIApplication) {
        app.buttons.matching(identifier: "calendarPanelButton").firstMatch.click()
        XCTAssertTrue(element(app, "calendarPanel").appears(timeout: 5), "the panel opened")
    }

    private func events(_ app: XCUIApplication, titled title: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: "calendarEvent")
            .matching(NSPredicate(format: "label BEGINSWITH %@", title + ","))
    }

    private func waitFor(_ app: XCUIApplication, _ title: String, count: Int,
                         timeout: TimeInterval = 10) -> Bool {
        UITestWait.until(timeout) { self.events(app, titled: title).count == count }
    }

    func testUnifiedMergesAndOneAccountFilters() {
        let app = launch()
        let all = element(app, "accountRail.all")
        if all.appears(timeout: 5) { all.click() }
        open(app)
        XCTAssertTrue(waitFor(app, "Design review", count: 1), "the first account's event")
        XCTAssertTrue(waitFor(app, "1:1 with Zoe", count: 1), "the second account's event")
        XCTAssertTrue(waitFor(app, "Team sync", count: 1), "the shared calendar once")
        XCTAssertTrue(waitFor(app, "Busy", count: 1), "the free/busy room")

        element(app, "accountRail.account.you@example.com").click()
        XCTAssertTrue(waitFor(app, "1:1 with Zoe", count: 0), "one account: only its calendars")
        XCTAssertTrue(waitFor(app, "Design review", count: 1))
        XCTAssertTrue(waitFor(app, "Team sync", count: 1), "its own copy of the shared calendar")
    }

    func testPickerShowsACalendarNotSelectedInGoogle() {
        let app = launch()
        open(app)
        XCTAssertTrue(waitFor(app, "Design review", count: 1))
        XCTAssertEqual(events(app, titled: "Side project").count, 0, "unselected in Google: hidden")
        element(app, "calendarPanelPicker").click()
        let item = app.menuItems.matching(NSPredicate(format: "title CONTAINS %@", "Side project")).firstMatch
        XCTAssertTrue(item.appears(timeout: 5), "the picker lists the calendar")
        item.click()
        XCTAssertTrue(waitFor(app, "Side project", count: 1), "shown once ticked")
    }

    func testPopoverShowsTheEventReadOnly() {
        let app = launch()
        open(app)
        let review = events(app, titled: "Design review").firstMatch
        XCTAssertTrue(review.appears(timeout: 10))
        // The accounts load one by one. Without the team calendar Design
        // review is drawn full width; Team sync and Lunch & learn then take
        // two of three columns, and a click at the old centre lands on Team
        // sync (CI, December 2026). Zoe's room ("Busy") is written last, and
        // her copy of the team calendar comes before it: click after both.
        XCTAssertTrue(waitFor(app, "Busy", count: 1), "the last account loaded")
        XCTAssertTrue(waitFor(app, "Team sync", count: 1), "the team calendar is shown")
        XCTAssertTrue(review.label.contains("not answered"), "the answer is in the label: \(review.label)")
        review.doubleClick()
        XCTAssertTrue(element(app, "calendarEventPopover").appears(timeout: 5))
        // A static text carries its string as its value on macOS.
        let title = element(app, "calendarPopoverTitle")
        XCTAssertEqual(title.value as? String ?? title.label, "Design review")
        XCTAssertTrue(element(app, "calendarPopoverLocation").exists)
        XCTAssertTrue(element(app, "calendarPopoverJoin").exists, "Meet: Join")
        XCTAssertTrue(element(app, "calendarPopoverGuests").exists)
        XCTAssertTrue(element(app, "calendarPopoverOpenInGoogle").exists)
        XCTAssertTrue(element(app, "calendarPopoverDescription").exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(UITestWait.until(5) { !self.element(app, "calendarEventPopover").exists })
    }
}
