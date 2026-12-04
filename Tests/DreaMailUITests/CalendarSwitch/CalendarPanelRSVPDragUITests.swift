import XCTest

/// The Calendar side panel's PR 4 with the demo's calendars: the fake
/// transport keeps what is written in memory for the app's run, never the
/// network. Needs `DREAMAIL_CALENDAR=YES`: CI's Calendar UI job only. Every
/// drag goes through `XCUICoordinate.drag(to:)` (UITestWait), the click-based
/// drag that works on macOS 27.
///
/// - Yes / No / Maybe in the popover of an invitation on the primary
///   calendar; dimmed with the reason on another calendar.
/// - Drag an event's body (move) and its bottom edge (resize), in
///   15-minute steps; a guest's event does not move.
/// - A recurring event asks "This event", "This and following events"
///   (PR 5; not on the series' first event) or "All events", for a drag,
///   an edit and a delete; "This and following" splits the series.
final class CalendarPanelRSVPDragUITests: XCTestCase {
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

    private func events(_ app: XCUIApplication, titled title: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: "calendarEvent")
            .matching(NSPredicate(format: "label BEGINSWITH %@", title + ","))
    }

    private func waitFor(_ app: XCUIApplication, _ title: String, count: Int,
                         timeout: TimeInterval = 10) -> Bool {
        UITestWait.until(timeout) { self.events(app, titled: title).count == count }
    }

    /// The panel on the next day, which opens at 8:00: the demo's 9:00 to
    /// 12:00 events are in view whatever the time of the run.
    private func openOnTheNextDay(_ app: XCUIApplication) {
        app.buttons.matching(identifier: "calendarPanelButton").firstMatch.click()
        XCTAssertTrue(element(app, "calendarPanel").appears(timeout: 5), "the panel opened")
        XCTAssertTrue(waitFor(app, "Design review", count: 1), "the demo day is in")
        element(app, "calendarPanelNext").click()
        XCTAssertTrue(waitFor(app, "Design review", count: 1), "the next demo day")
    }

    private func popover(_ app: XCUIApplication, for title: String) {
        let event = events(app, titled: title).firstMatch
        XCTAssertTrue(event.appears(timeout: 10), title)
        // A click selects; a double click opens (as Gmail's).
        event.doubleClick()
        XCTAssertTrue(element(app, "calendarEventPopover").appears(timeout: 5),
                      "popover of \(title); selection trail: " + element(app, "calendarPanelSelectionProbe").label)
    }

    private func closePopover(_ app: XCUIApplication) {
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(UITestWait.until(5) { !self.element(app, "calendarEventPopover").exists })
    }

    private func text(_ element: XCUIElement) -> String {
        element.value as? String ?? element.label
    }

    /// Drags from a point of the element (normalized `y`) by `dy`.
    private func drag(_ element: XCUIElement, fromY y: CGFloat, by dy: CGFloat) {
        let from = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y))
        from.drag(to: from.withOffset(CGVector(dx: 0, dy: dy)))
    }

    private func top(_ app: XCUIApplication, _ title: String) -> CGFloat {
        events(app, titled: title).firstMatch.frame.minY
    }

    func testAnswerAnInvitationFromThePopover() {
        let app = launch()
        openOnTheNextDay(app)
        popover(app, for: "Design review")
        XCTAssertTrue(element(app, "calendarPopoverRSVP").appears(timeout: 5), "Going? Yes / No / Maybe")
        let yes = element(app, "calendarPopoverRSVPYes")
        XCTAssertTrue(yes.isEnabled, "an invitation on the primary calendar")
        XCTAssertTrue(element(app, "calendarPopoverRSVPNo").isEnabled)
        XCTAssertTrue(element(app, "calendarPopoverRSVPMaybe").isEnabled)
        XCTAssertFalse(element(app, "calendarPopoverRSVPNote").exists)
        yes.click()
        XCTAssertTrue(UITestWait.until(10) {
            self.events(app, titled: "Design review").firstMatch.label.hasSuffix(", accepted")
        }, "the answer is on the block: \(events(app, titled: "Design review").firstMatch.label)")
        XCTAssertFalse(app.buttons["Send"].exists, "an answer never asks: Google tells the organizer")
        if element(app, "calendarEventPopover").exists { closePopover(app) }

        // Team sync is on a shared calendar: the card would answer by e-mail.
        popover(app, for: "Team sync")
        XCTAssertFalse(element(app, "calendarPopoverRSVPYes").isEnabled)
        XCTAssertEqual(text(element(app, "calendarPopoverRSVPNote")),
                       "Invitations are answered here only on your primary calendar.")
        closePopover(app)
    }

    /// 1:1 with Zoe (11:30–12:00) is Zoe's own event, without guests: no
    /// prompt. One hour row is 48 points.
    func testDragMovesAndResizesAnEvent() {
        let app = launch()
        openOnTheNextDay(app)
        let event = events(app, titled: "1:1 with Zoe").firstMatch
        XCTAssertTrue(event.appears(timeout: 10))
        let before = event.frame
        drag(event, fromY: 0.3, by: 48)
        XCTAssertTrue(UITestWait.until(10) { abs(self.top(app, "1:1 with Zoe") - (before.minY + 48)) <= 3 },
                      "moved an hour later: \(before.minY) → \(top(app, "1:1 with Zoe"))")
        XCTAssertFalse(app.buttons["Send"].exists, "no guests: no prompt")
        XCTAssertFalse(element(app, "calendarPanelWriteMessage").exists, "saved")

        let moved = event.frame
        XCTAssertEqual(moved.height, 22, accuracy: 2, "a 30-minute block: half an hour row, less its gap")
        // The bottom edge: its own element, 6 points high.
        let edge = app.descendants(matching: .any).matching(identifier: "calendarEventResize")
            .matching(NSPredicate(format: "label == %@", "End of 1:1 with Zoe")).firstMatch
        XCTAssertTrue(edge.appears(timeout: 5), "the resize edge")
        XCTAssertEqual(edge.frame.maxY, moved.maxY, accuracy: 1, "at the block's bottom")
        drag(edge, fromY: 0.5, by: 24)
        XCTAssertTrue(UITestWait.until(10) {
            self.events(app, titled: "1:1 with Zoe").firstMatch.frame.height >= moved.height + 20
        }, "half an hour longer: \(moved.height) → \(events(app, titled: "1:1 with Zoe").firstMatch.frame.height)")
        XCTAssertEqual(top(app, "1:1 with Zoe"), moved.minY, accuracy: 3, "the start stays")

        element(app, "calendarPanelRefresh").click()
        XCTAssertTrue(UITestWait.until(10) { abs(self.top(app, "1:1 with Zoe") - (before.minY + 48)) <= 3 },
                      "written in the (demo) calendar")

        // A guest's event, without "guests can modify": it does not move.
        let review = events(app, titled: "Design review").firstMatch
        let reviewTop = review.frame.minY
        drag(review, fromY: 0.5, by: 48)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(review.frame.minY, reviewTop, accuracy: 1, "no drag on an event the user cannot change")
        XCTAssertFalse(app.buttons["Send"].exists)
        XCTAssertFalse(element(app, "calendarPanelEditor").exists, "nor a new event under it")
    }

    func testRecurringEventsAskThisOrAllEvents() {
        let app = launch()
        openOnTheNextDay(app)
        let standup = events(app, titled: "Daily stand-up").firstMatch
        XCTAssertTrue(standup.appears(timeout: 10))
        let before = standup.frame.minY
        drag(standup, fromY: 0.5, by: 48)
        let this = app.buttons["This event"].firstMatch
        XCTAssertTrue(this.appears(timeout: 5), "the series question")
        XCTAssertTrue(app.buttons["All events"].firstMatch.exists)
        XCTAssertTrue(app.buttons["This and following events"].exists, "PR 5: not the series' first event")
        this.click()
        XCTAssertTrue(UITestWait.until(10) { abs(self.top(app, "Daily stand-up") - (before + 48)) <= 3 },
                      "this instance moved an hour later")

        // The day after: rename the whole series from the editor.
        element(app, "calendarPanelNext").click()
        XCTAssertTrue(waitFor(app, "Design review", count: 1))
        popover(app, for: "Daily stand-up")
        element(app, "calendarPopoverEdit").click()
        let title = element(app, "calendarEditorTitle")
        XCTAssertTrue(title.appears(timeout: 5))
        title.click()
        title.typeKey("a", modifierFlags: .command)
        title.typeText("Team stand-up")
        let save = element(app, "calendarEditorSave")
        XCTAssertTrue(UITestWait.until(5) { save.isEnabled })
        save.click()
        let all = app.buttons["All events"].firstMatch
        XCTAssertTrue(all.appears(timeout: 5), "the series question on save")
        all.click()
        XCTAssertTrue(waitFor(app, "Team stand-up", count: 1), "renamed here")
        element(app, "calendarPanelNext").click()
        XCTAssertTrue(waitFor(app, "Team stand-up", count: 1), "and on the next day: the whole series")
        element(app, "calendarPanelPrevious").click()
        element(app, "calendarPanelPrevious").click()
        XCTAssertTrue(waitFor(app, "Daily stand-up", count: 1),
                      "the instance moved on its own keeps its own changes")
    }

    /// "This and following events" on the demo's stand-up (first two weeks
    /// ago): an edit from tomorrow makes a new series and leaves today's
    /// event as it was; a delete from the day after ends the new series
    /// there, once its "Undo" notice has gone.
    func testThisAndFollowingSplitsTheSeriesForEditAndDelete() {
        let app = launch()
        openOnTheNextDay(app)
        popover(app, for: "Daily stand-up")
        element(app, "calendarPopoverEdit").click()
        let title = element(app, "calendarEditorTitle")
        XCTAssertTrue(title.appears(timeout: 5))
        title.click()
        title.typeKey("a", modifierFlags: .command)
        title.typeText("New stand-up")
        let save = element(app, "calendarEditorSave")
        XCTAssertTrue(UITestWait.until(5) { save.isEnabled })
        save.click()
        let following = app.buttons["This and following events"].firstMatch
        XCTAssertTrue(following.appears(timeout: 10), "offered: not the series' first event")
        following.click()
        XCTAssertTrue(waitFor(app, "New stand-up", count: 1), "renamed from here")
        XCTAssertTrue(waitFor(app, "Daily stand-up", count: 0), "the old series ends before it")
        element(app, "calendarPanelNext").click()
        XCTAssertTrue(waitFor(app, "Design review", count: 1))
        XCTAssertTrue(waitFor(app, "New stand-up", count: 1), "and on the following days")
        element(app, "calendarPanelPrevious").click()
        element(app, "calendarPanelPrevious").click()
        XCTAssertTrue(waitFor(app, "Design review", count: 1))
        XCTAssertTrue(waitFor(app, "Daily stand-up", count: 1), "today: the original series, unchanged")
        XCTAssertTrue(waitFor(app, "New stand-up", count: 0))

        // The day after tomorrow: the new series' second event.
        element(app, "calendarPanelNext").click()
        element(app, "calendarPanelNext").click()
        XCTAssertTrue(waitFor(app, "Design review", count: 1))
        popover(app, for: "New stand-up")
        element(app, "calendarPopoverDelete").click()
        let deleteFollowing = app.buttons["This and following events"].firstMatch
        XCTAssertTrue(deleteFollowing.appears(timeout: 10), "the same choice on delete")
        deleteFollowing.click()
        XCTAssertTrue(element(app, "calendarPanelUndoNotice").appears(timeout: 5), "Event deleted · Undo")
        XCTAssertTrue(waitFor(app, "New stand-up", count: 0), "hidden while the notice is up")
        XCTAssertTrue(UITestWait.until(20) { !self.element(app, "calendarPanelUndoNotice").exists },
                      "the notice ends and the delete goes")
        XCTAssertTrue(waitFor(app, "New stand-up", count: 0), "gone from here")
        element(app, "calendarPanelNext").click()
        XCTAssertTrue(waitFor(app, "Design review", count: 1))
        XCTAssertTrue(waitFor(app, "New stand-up", count: 0), "and after")
        element(app, "calendarPanelPrevious").click()
        element(app, "calendarPanelPrevious").click()
        XCTAssertTrue(waitFor(app, "Design review", count: 1))
        XCTAssertTrue(waitFor(app, "New stand-up", count: 1), "the day before: kept")
    }
}
