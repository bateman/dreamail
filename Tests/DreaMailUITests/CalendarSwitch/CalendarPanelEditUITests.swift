import XCTest

/// The Calendar side panel's writes (PR 3 of the plan), with the demo's
/// calendars: the fake transport keeps what is written in memory for the
/// app's run, never the network. Needs `DREAMAIL_CALENDAR=YES`: CI's
/// Calendar UI job only.
///
/// - Create from the "+" button, edit and delete an event without guests:
///   no guest prompt.
/// - With a guest: Gmail's prompt on create ("Don't send") and on delete
///   ("Send").
/// - A click on an empty slot: the editor in the panel (DEC-132), then ↗.
/// - Read-only calendar, recurring event and an invitation: edit refused,
///   with the reason in the popover.
/// - A click selects, a double click or Return opens the popover, a right
///   click shows its actions; closing the panel during "Undo" deletes.
final class CalendarPanelEditUITests: XCTestCase {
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

    private func open(_ app: XCUIApplication) {
        app.buttons.matching(identifier: "calendarPanelButton").firstMatch.click()
        XCTAssertTrue(element(app, "calendarPanel").appears(timeout: 5), "the panel opened")
        XCTAssertTrue(waitFor(app, "Design review", count: 1), "the demo day is in")
        // The second account's calendars come in a moment later and narrow
        // the 10:00 columns: a click aimed before then lands on a neighbour.
        XCTAssertTrue(waitFor(app, "Team sync", count: 1), "the team calendar is in")
        XCTAssertTrue(waitFor(app, "Lunch & learn", count: 1))
    }

    /// The block's frame is the same on two reads in a row: the layout no
    /// longer moves under the pointer.
    private func settled(_ element: XCUIElement) -> Bool {
        var last = CGRect.null
        return UITestWait.until(5) {
            let now = element.frame
            defer { last = now }
            return now == last
        }
    }

    private func events(_ app: XCUIApplication, titled title: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: "calendarEvent")
            .matching(NSPredicate(format: "label BEGINSWITH %@", title + ","))
    }

    private func waitFor(_ app: XCUIApplication, _ title: String, count: Int,
                         timeout: TimeInterval = 10) -> Bool {
        UITestWait.until(timeout) { self.events(app, titled: title).count == count }
    }

    private func type(_ app: XCUIApplication, into id: String, _ text: String, replacing: Bool = false) {
        let field = element(app, id)
        XCTAssertTrue(field.appears(timeout: 5), id)
        field.click()
        if replacing { field.typeKey("a", modifierFlags: .command) }
        field.typeText(text)
    }

    private func save(_ app: XCUIApplication) {
        let save = element(app, "calendarEditorSave")
        XCTAssertTrue(save.appears(timeout: 5))
        XCTAssertTrue(UITestWait.until(5) { save.isEnabled }, "Save is enabled")
        save.click()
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

    func testCreateEditDeleteWithoutGuests() {
        let app = launch()
        open(app)
        element(app, "calendarPanelCreate").click()
        XCTAssertTrue(element(app, "calendarEventEditor").appears(timeout: 5), "the full editor")
        XCTAssertTrue(element(app, "calendarEditorZone").exists, "the time zone is shown")
        type(app, into: "calendarEditorTitle", "Demo planning")
        save(app)
        XCTAssertTrue(waitFor(app, "Demo planning", count: 1), "created, no prompt without guests")
        XCTAssertFalse(app.sheets.buttons["Send"].exists)

        popover(app, for: "Demo planning")
        let edit = element(app, "calendarPopoverEdit")
        XCTAssertTrue(edit.isEnabled, "the organizer edits")
        edit.click()
        type(app, into: "calendarEditorTitle", "Demo review", replacing: true)
        save(app)
        XCTAssertTrue(waitFor(app, "Demo review", count: 1), "renamed")
        XCTAssertTrue(waitFor(app, "Demo planning", count: 0))

        popover(app, for: "Demo review")
        element(app, "calendarPopoverDelete").click()
        XCTAssertTrue(waitFor(app, "Demo review", count: 0), "hidden at once, no prompt without guests")
        let undo = element(app, "calendarPanelUndo")
        XCTAssertTrue(undo.appears(timeout: 5), "Event deleted · Undo")
        undo.click()
        XCTAssertTrue(waitFor(app, "Demo review", count: 1), "Undo: back, nothing was sent")

        popover(app, for: "Demo review")
        element(app, "calendarPopoverDelete").click()
        XCTAssertTrue(waitFor(app, "Demo review", count: 0))
        XCTAssertTrue(UITestWait.until(15) { !self.element(app, "calendarPanelUndo").exists },
                      "the notice ends after 10 s")
        element(app, "calendarPanelRefresh").click()
        XCTAssertTrue(waitFor(app, "Demo review", count: 0), "deleted in the (demo) calendar")
    }

    /// Gmail's click model: a click selects, a double click or Return
    /// opens the popover, a right click shows the popover's actions.
    func testClickSelectsDoubleClickOpensRightClickActs() {
        let app = launch()
        open(app)
        let review = events(app, titled: "Design review").firstMatch
        XCTAssertTrue(review.appears(timeout: 10))
        XCTAssertTrue(settled(review), "the day's layout settled: \(review.frame)")
        review.click()
        XCTAssertTrue(UITestWait.until(5) { self.text(review) == "selected" },
                      "a click selects; value \(text(review)); frame \(review.frame); "
                      + "Team sync \(events(app, titled: "Team sync").firstMatch.frame); selection trail: "
                      + element(app, "calendarPanelSelectionProbe").label)
        XCTAssertFalse(element(app, "calendarEventPopover").appears(timeout: 2), "and opens nothing")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element(app, "calendarEventPopover").appears(timeout: 5), "Return opens the selected event")
        closePopover(app)

        let sync = events(app, titled: "Team sync").firstMatch
        sync.click()
        XCTAssertTrue(UITestWait.until(5) { self.text(sync) == "selected" },
                      "selection trail: " + element(app, "calendarPanelSelectionProbe").label)
        XCTAssertNotEqual(text(review), "selected", "one selection at a time")

        review.doubleClick()
        XCTAssertTrue(element(app, "calendarEventPopover").appears(timeout: 5),
                      "a double click opens; selection trail: " + element(app, "calendarPanelSelectionProbe").label)
        closePopover(app)

        // Read-only: the menu dims what the popover dims.
        let holiday = events(app, titled: "Example Day").firstMatch
        holiday.rightClick()
        XCTAssertTrue(app.menuItems["Open"].appears(timeout: 5), "the event's menu")
        XCTAssertFalse(app.menuItems["Edit event"].isEnabled, "holidays: read-only")
        XCTAssertFalse(app.menuItems["Delete event"].isEnabled)
        XCTAssertFalse(app.menuItems["Yes"].exists, "not an invitation")
        app.menuItems["Open"].click()
        XCTAssertTrue(element(app, "calendarEventPopover").appears(timeout: 5), "Open: the popover")
        closePopover(app)

        // An invitation: the answer from the menu, through the same write.
        review.rightClick()
        XCTAssertTrue(app.menuItems["Remove from calendar"].appears(timeout: 5), "a guest's own copy")
        XCTAssertTrue(app.menuItems["Remove from calendar"].isEnabled)
        let maybe = app.menuItems["Maybe"]
        XCTAssertTrue(maybe.isEnabled, "an invitation on the primary calendar")
        maybe.click()
        XCTAssertTrue(UITestWait.until(10) {
            self.events(app, titled: "Design review").firstMatch.label.hasSuffix(", maybe")
        }, "answered: \(events(app, titled: "Design review").firstMatch.label)")
    }

    /// Closing the panel during "Event deleted · Undo" sends the delete at
    /// once, as Gmail does; only Undo stops it.
    func testClosingThePanelDuringTheUndoNoticeDeletes() {
        let app = launch()
        open(app)
        element(app, "calendarPanelCreate").click()
        type(app, into: "calendarEditorTitle", "Demo closing")
        save(app)
        XCTAssertTrue(waitFor(app, "Demo closing", count: 1))
        let event = events(app, titled: "Demo closing").firstMatch
        event.rightClick()
        XCTAssertTrue(app.menuItems["Delete event"].appears(timeout: 5))
        app.menuItems["Delete event"].click()
        XCTAssertTrue(element(app, "calendarPanelUndo").appears(timeout: 5), "Event deleted · Undo")
        element(app, "calendarPanelClose").click()
        XCTAssertTrue(UITestWait.until(5) { !self.element(app, "calendarPanel").exists }, "closed")
        open(app)
        XCTAssertFalse(element(app, "calendarPanelUndo").exists, "the notice went with the panel")
        XCTAssertTrue(waitFor(app, "Demo closing", count: 0), "deleted, not back")
        element(app, "calendarPanelRefresh").click()
        XCTAssertTrue(waitFor(app, "Demo closing", count: 0), "deleted in the (demo) calendar")
    }

    func testGuestPromptOnCreateAndDelete() {
        let app = launch()
        open(app)
        element(app, "calendarPanelCreate").click()
        type(app, into: "calendarEditorTitle", "Guest check")
        type(app, into: "calendarEditorGuests", "kim@example.com")
        save(app)
        let invite = app.staticTexts.matching(NSPredicate(
            format: "value CONTAINS %@ OR label CONTAINS %@",
            "send invitation emails to Google Calendar guests", "send invitation emails to Google Calendar guests"))
            .firstMatch
        XCTAssertTrue(invite.appears(timeout: 5), "Gmail's invitation prompt")
        let dontSend = app.buttons["Don't send"].firstMatch
        XCTAssertTrue(dontSend.exists)
        XCTAssertTrue(app.buttons["Send"].firstMatch.exists)
        dontSend.click()
        XCTAssertTrue(waitFor(app, "Guest check", count: 1))

        popover(app, for: "Guest check")
        element(app, "calendarPopoverDelete").click()
        let cancel = app.staticTexts.matching(NSPredicate(
            format: "value CONTAINS %@ OR label CONTAINS %@", "cancellation emails", "cancellation emails"))
            .firstMatch
        XCTAssertTrue(cancel.appears(timeout: 5), "Gmail's cancellation prompt")
        app.buttons["Send"].firstMatch.click()
        XCTAssertTrue(waitFor(app, "Guest check", count: 0))
    }

    /// Another day opens at 8:00. 12:00–13:00 is empty in the demo and in
    /// the middle of the visible hours, away from the scroll view's edges.
    func testAClickOnAnEmptySlotOpensTheEditorInThePanel() {
        let app = launch()
        open(app)
        element(app, "calendarPanelNext").click()
        let grid = element(app, "calendarPanelGrid")
        XCTAssertTrue(grid.appears(timeout: 5))
        XCTAssertTrue(waitFor(app, "Design review", count: 1), "the next demo day")
        let slot = grid.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 120, dy: 12.25 * 48))
        slot.click()
        XCTAssertTrue(element(app, "calendarPanelEditor").appears(timeout: 5),
                      "the editor in the panel (write message: "
                      + "\(element(app, "calendarPanelWriteMessage").exists))")
        XCTAssertEqual(app.popovers.count, 0, "no popover")
        XCTAssertFalse(element(app, "calendarPanelGrid").exists, "in place of the day")
        type(app, into: "calendarEditorTitle", "Quick one")
        // Gmail's "More options": ↗, the large editor with what was typed.
        element(app, "calendarEditorExpand").click()
        XCTAssertTrue(UITestWait.until(5) { !self.element(app, "calendarPanelEditor").exists },
                      "the panel's editor went to the large one")
        XCTAssertTrue(element(app, "calendarEventEditor").appears(timeout: 5), "the large editor")
        let title = element(app, "calendarEditorTitle")
        XCTAssertEqual(text(title), "Quick one", "what was typed goes along")
        type(app, into: "calendarEditorLocation", "Room 3")
        save(app)
        XCTAssertTrue(waitFor(app, "Quick one", count: 1))
    }

    func testReadOnlyAndInvitationsAreRefusedWithAReason() {
        let app = launch()
        open(app)

        popover(app, for: "Example Day")
        XCTAssertFalse(element(app, "calendarPopoverEdit").isEnabled, "holidays: read-only")
        XCTAssertFalse(element(app, "calendarPopoverDelete").isEnabled)
        XCTAssertEqual(text(element(app, "calendarPopoverNote")), "This calendar is read-only.")
        closePopover(app)

        popover(app, for: "Daily stand-up")
        XCTAssertTrue(element(app, "calendarPopoverEdit").isEnabled,
                      "recurring: \"This event\" or \"All events\" (PR 4)")
        closePopover(app)

        popover(app, for: "Design review")
        XCTAssertTrue(element(app, "calendarPopoverEdit").isEnabled, "a guest still sets their own colour")
        let remove = element(app, "calendarPopoverDelete")
        XCTAssertTrue(remove.isEnabled, "a guest removes it from their own calendar")
        XCTAssertEqual(text(element(app, "calendarPopoverNote")), "Only the organizer can change this event.")
        remove.click()
        XCTAssertTrue(app.buttons["Remove"].firstMatch.appears(timeout: 5),
                      "Remove this event from your calendar? The organizer is not notified.")
        app.buttons["Cancel"].firstMatch.click()
        XCTAssertTrue(waitFor(app, "Design review", count: 1), "cancelled: still there")
    }
}
