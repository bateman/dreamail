import XCTest

/// Compose "⋮" → Help me schedule (DEC-188) with the demo inbox and the
/// demo calendars (fake transport, never the network). Needs
/// `DREAMAIL_CALENDAR=YES`: CI's Calendar UI job only. ComposeFooterUITests
/// checks that the item is not there with the switch off.
///
/// The window suggests free times of the user's calendar, the Times tab
/// lists them and removes one, "Propose N times" puts the card in the
/// body, and the card's "T" turns it into text with a Google Calendar link
/// per time.
final class ComposeHelpMeScheduleUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        // Three panes on any host: the list stays beside the open
        // conversation, so "never the conversation" can see its row. CI's
        // 1024 pt screen is under the 1080 pt default (compact layout, no list).
        app.launchEnvironment["DREAMAIL_UI_TEST_WINDOW_WIDTH"] = "1024"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-readingPaneHidden", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-composePlainText", "NO", "-composeDefaultFullScreen", "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    private func element(_ root: XCUIElement, _ id: String) -> XCUIElement {
        root.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func openNewMessage(_ app: XCUIApplication) -> XCUIElement {
        let row = element(app, "threadRow.you@example.com:t1")
        XCTAssertTrue(row.appears(timeout: 10))
        row.click()
        XCTAssertTrue(element(app, "threadSubject").appears(timeout: 5))
        app.typeKey("c", modifierFlags: [])
        let card = element(app, "composeCard")
        XCTAssertTrue(card.appears(timeout: 5), "a new message")
        return card
    }

    private func bodyText(_ app: XCUIApplication, _ card: XCUIElement) -> String {
        let byId = app.textViews.matching(identifier: "compose.body").firstMatch
        if byId.exists { return byId.value as? String ?? "" }
        return card.textViews.allElementsBoundByIndex.compactMap { $0.value as? String }.joined(separator: "\n")
    }

    func testProposeTimesInsertsTheCardAndTextFormatReplacesIt() {
        let app = launch()
        let card = openNewMessage(app)
        let more = element(card, "compose.moreTools")
        XCTAssertTrue(more.appears(timeout: 5))
        more.click()
        let item = app.menuItems["Help me schedule"]
        XCTAssertTrue(item.appears(timeout: 5), "Calendar on: ⋮ has Help me schedule")
        item.click()

        // The window opens with Gmail's suggestion: free times, none past.
        let window = element(app, "helpMeSchedule")
        XCTAssertTrue(window.appears(timeout: 5), "the Meeting with … window")
        let propose = element(app, "helpMeSchedule.propose")
        XCTAssertTrue(UITestWait.until(10) { propose.exists && propose.isEnabled }, "times are suggested")
        let times = app.descendants(matching: .any).matching(identifier: "helpMeSchedule.time")
        element(app, "helpMeSchedule.tab.Times").click()
        XCTAssertTrue(UITestWait.until(5) { times.count > 1 }, "the Times tab lists them: \(times.count)")
        let count = times.count
        XCTAssertEqual(propose.label, "Propose \(count) times")
        XCTAssertGreaterThan(app.descendants(matching: .any).matching(identifier: "helpMeSchedule.slot").count, 0,
                             "the week shows them as proposed blocks")

        // × on a time removes it.
        times.element(boundBy: 0).buttons.firstMatch.click()
        XCTAssertTrue(UITestWait.until(5) { times.count == count - 1 }, "one fewer: \(times.count)")
        XCTAssertEqual(propose.label, count - 1 == 1 ? "Propose 1 time" : "Propose \(count - 1) times")

        propose.click()
        XCTAssertTrue(UITestWait.until(5) { !window.exists }, "the window closes")
        let meeting = element(card, "compose.meetingCard")
        XCTAssertTrue(meeting.appears(timeout: 5), "the card is in the body")
        XCTAssertFalse(bodyText(app, card).contains("calendar.google.com"), "the editor's text has no card")

        // The card's toolbar: "T" changes it to text, a link per time.
        element(card, "compose.meeting.edit").click()
        let toText = element(card, "compose.meeting.text")
        XCTAssertTrue(toText.appears(timeout: 5), "the toolbar is up")
        XCTAssertTrue(element(card, "compose.meeting.duration").exists)
        XCTAssertTrue(element(card, "compose.meeting.dates").exists)

        // × Remove takes the card away; ⌘Z brings it back.
        let remove = element(card, "compose.meeting.remove")
        XCTAssertTrue(remove.exists, "the toolbar has Remove")
        remove.click()
        XCTAssertTrue(UITestWait.until(5) { !meeting.exists }, "Remove takes the card away")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(meeting.appears(timeout: 5), "⌘Z brings the card back")

        // Selected, Delete removes it too (and ⌘Z restores it again).
        meeting.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.9)).click()
        app.typeKey(XCUIKeyboardKey.delete, modifierFlags: [])
        XCTAssertTrue(UITestWait.until(5) { !meeting.exists }, "Delete removes the selected card")
        XCTAssertTrue(element(app, "threadRow.you@example.com:t1").exists, "and never the conversation")
        XCTAssertTrue(element(app, "threadSubject").exists, "which stays open")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(meeting.appears(timeout: 5), "⌘Z brings it back")

        element(card, "compose.meeting.edit").click()
        XCTAssertTrue(toText.appears(timeout: 5), "the toolbar is up again")
        toText.click()
        XCTAssertTrue(UITestWait.until(5) { !meeting.exists }, "the card is gone")
        XCTAssertTrue(UITestWait.until(5) {
            bodyText(app, card).contains("](https://calendar.google.com/calendar/render?action=TEMPLATE")
        }, "the times are text with their links: \(bodyText(app, card))")
    }
}
