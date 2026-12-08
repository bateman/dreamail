import XCTest

/// Ask AI's `create_calendar_event` (DEC-171): the model proposes, the user
/// sees the event on the confirm card and adds it. Needs both switches
/// (CI's Calendar job turns AI on too). The UI-test build's fake model
/// proposes "Budget review" tomorrow 10:00–11:00 in Room 2 on the demo's
/// "Side project" calendar; the demo's fake transport keeps the write in
/// memory, never the network.
final class AskAICalendarEventUITests: XCTestCase {
    func testEventIsAddedOnlyAfterTheUserConfirms() {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO",
                                "-readingPaneHidden", "NO", "-threadOpenStyle", "readingPane"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()

        // Demo t1 is open: Dana is on it, Sam is not.
        let row = app.descendants(matching: .any).matching(identifier: "threadRow.you@example.com:t1").firstMatch
        XCTAssertTrue(row.appears(timeout: 10))
        row.click()
        app.typeKey("m", modifierFlags: [.command, .option])
        let input = app.descendants(matching: .any).matching(identifier: "askAIInput").firstMatch
        XCTAssertTrue(input.appears(timeout: 5), "Ask AI opens")
        input.click()
        input.typeText("Add an event for the budget review\r")

        let card = app.descendants(matching: .any).matching(identifier: "askAIConfirmCard").firstMatch
        XCTAssertTrue(card.appears(timeout: 10), "the event waits on the confirm card")
        let summary = card.staticTexts.matching(NSPredicate(
            format: "value CONTAINS %@ AND value CONTAINS %@", "“Budget review”", "the calendar Side project")).firstMatch
        XCTAssertTrue(summary.exists, "the card names the event and its calendar")
        let guests = card.staticTexts.matching(NSPredicate(
            format: "value CONTAINS %@ AND value CONTAINS %@",
            "invitation to 2 guests: dana@brightloop.io, sam@example.org",
            "Warning: guest not on the thread: sam@example.org")).firstMatch
        XCTAssertTrue(guests.exists, "the card names the guests and flags the one not on the thread")
        let addButton = card.buttons["Add to calendar"]
        XCTAssertTrue(addButton.exists)
        XCTAssertFalse(addButton.isEnabled, "the details are reviewed first")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Added “Budget review”", "Added “Budget review”"))
            .firstMatch.exists, "nothing written before the click")
        card.buttons["Show full details"].click()
        XCTAssertTrue(card.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Location: Room 2", "Location: Room 2"))
            .firstMatch.exists)
        XCTAssertTrue(UITestWait.until(5) { addButton.isEnabled })
        let shot = XCTAttachment(screenshot: card.screenshot())
        shot.name = "Ask AI event confirm card"
        shot.lifetime = .keepAlways
        add(shot)
        // The expanded card scrolls above the composer, its buttons below
        // the body (the user passes the details on the way to them). On a
        // short window (CI's 768 pt screen) they start below the fold, and
        // `isHittable` still says yes there: compare with the scroll view.
        let region = app.scrollViews.containing(.any, identifier: "askAIConfirmCard").firstMatch
        for _ in 0..<8 where addButton.frame.maxY > region.frame.maxY {
            region.scroll(byDeltaX: 0, deltaY: -200)
        }
        XCTAssertLessThanOrEqual(addButton.frame.maxY, region.frame.maxY, "Add to calendar is scrolled into view")
        addButton.click()

        let done = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Added “Budget review” to the calendar Side project", "Added “Budget review” to the calendar Side project")).firstMatch
        XCTAssertTrue(done.appears(timeout: 10), "the tool result says the event was added")
        XCTAssertFalse(card.exists, "the card is gone")
    }
}
