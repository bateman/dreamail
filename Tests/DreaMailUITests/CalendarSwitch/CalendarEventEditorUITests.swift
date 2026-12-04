import XCTest
import AppKit

/// The event editor as Google Calendar's quick editor in Gmail on the web,
/// on the demo's calendars (the fake transport keeps writes in memory for
/// the app's run, never the network). Needs `DREAMAIL_CALENDAR=YES`: CI's
/// Calendar UI job only.
///
/// - The rows top to bottom: title, time, guests, Meet, place,
///   description, calendar; Save at the bottom right.
/// - Guests as chips: typed with a comma or Return, pasted as a list,
///   picked from the contacts, an invalid one flagged and blocking Save.
/// - The right-click menu of an own event.
/// - "Add Google Meet": the link once Google has made it.
/// - A Zoom link pasted in the place: "Join with Zoom".
final class CalendarEventEditorUITests: XCTestCase {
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

    private func waitFor(_ app: XCUIApplication, _ title: String, count: Int) -> Bool {
        UITestWait.until(10) { self.events(app, titled: title).count == count }
    }

    /// The panel with the demo day, then the full editor from "+".
    private func openEditor(_ app: XCUIApplication) {
        app.buttons.matching(identifier: "calendarPanelButton").firstMatch.click()
        XCTAssertTrue(element(app, "calendarPanel").appears(timeout: 5), "the panel opened")
        XCTAssertTrue(waitFor(app, "Design review", count: 1), "the demo day is in")
        element(app, "calendarPanelCreate").click()
        XCTAssertTrue(element(app, "calendarEventEditor").appears(timeout: 5), "the full editor")
    }

    private func chip(_ app: XCUIApplication, _ address: String) -> XCUIElement {
        element(app, "addressChip.Guests.\(address)")
    }

    private func save(_ app: XCUIApplication) {
        let save = element(app, "calendarEditorSave")
        XCTAssertTrue(UITestWait.until(5) { save.isEnabled }, "Save is enabled")
        save.click()
    }

    func testRowsAreLaidOutAsGoogleCalendarsQuickEditor() {
        let app = launch()
        openEditor(app)
        let ids = ["calendarEditorTitle", "calendarEditorDate", "calendarEditorAllDay", "calendarEditorRepeat",
                   "calendarEditorGuests", "calendarEditorMeet", "calendarEditorLocation",
                   "calendarEditorDescription", "calendarEditorCalendar", "calendarEditorSave"]
        let frames = ids.map { id -> CGRect in
            let field = element(app, id)
            XCTAssertTrue(field.appears(timeout: 5), "\(id) is in the editor")
            return field.frame
        }
        for (index, pair) in zip(frames, frames.dropFirst()).enumerated() {
            XCTAssertLessThan(pair.0.midY, pair.1.midY, "\(ids[index]) is above \(ids[index + 1])")
        }
        // The start and end times are chips on the date's line.
        for id in ["calendarEditorStart", "calendarEditorEnd"] {
            let time = element(app, id)
            XCTAssertTrue(time.exists, id)
            XCTAssertEqual(time.frame.midY, frames[1].midY, accuracy: 6, "\(id) on the date's line")
            XCTAssertGreaterThan(time.frame.minX, frames[1].maxX, "\(id) after the date")
        }
        XCTAssertTrue(element(app, "calendarEditorZone").exists, "the time zone link")
        // All the fields start at one column, right of the icons.
        let column = element(app, "calendarEditorLocation").frame.minX
        for id in ["calendarEditorDate", "calendarEditorDescription"] {
            XCTAssertEqual(element(app, id).frame.minX, column, accuracy: 12, "\(id) in the fields' column")
        }
        // Save at the bottom right, right of Cancel.
        let editor = element(app, "calendarEventEditor").frame
        let saveFrame = frames.last ?? .zero
        XCTAssertGreaterThan(saveFrame.minX, element(app, "calendarEditorCancel").frame.maxX)
        XCTAssertLessThan(editor.maxX - saveFrame.maxX, 40, "Save at the right edge")
        XCTAssertEqual(element(app, "calendarEditorRepeat").value as? String, "Does not repeat")
        element(app, "calendarEditorCancel").click()
    }

    func testGuestsAreChips() {
        let app = launch()
        openEditor(app)
        let field = element(app, "calendarEditorGuests")
        XCTAssertTrue(field.appears(timeout: 5))
        XCTAssertEqual(field.placeholderValue, "Add guests")
        field.click()

        // A comma and Return make chips; the field is empty again.
        field.typeText("kim@example.com,")
        XCTAssertTrue(chip(app, "kim@example.com").appears(timeout: 5), "a comma makes a chip")
        field.typeText("lee@example.org\r")
        XCTAssertTrue(chip(app, "lee@example.org").appears(timeout: 5), "Return makes a chip")
        XCTAssertEqual(field.value as? String ?? "", "")

        // A pasted list: one chip each.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("ana@example.net, sam@example.net max@example.net", forType: .string)
        field.typeKey("v", modifierFlags: .command)
        for address in ["ana@example.net", "sam@example.net", "max@example.net"] {
            XCTAssertTrue(chip(app, address).appears(timeout: 5), "pasted: \(address)")
        }

        // An address that is not one: an error chip, and no Save.
        field.typeText("bad@example\r")
        XCTAssertTrue(chip(app, "bad@example").appears(timeout: 5), "kept as a chip")
        let problem = element(app, "calendarEditorProblem")
        XCTAssertTrue(problem.appears(timeout: 5), "the problem is said")
        XCTAssertFalse(element(app, "calendarEditorSave").isEnabled, "no Save with an invalid guest")
        // Backspace selects the last chip, a second one removes it.
        field.typeKey(.delete, modifierFlags: [])
        field.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(UITestWait.until(5) { !self.chip(app, "bad@example").exists }, "removed")
        XCTAssertTrue(UITestWait.until(5) { !problem.exists })

        // From the contacts mined from the demo's mail.
        field.typeText("dana")
        let suggestion = app.buttons.matching(NSPredicate(
            format: "identifier == 'addressSuggestion.Guests.dana@brightloop.io' "
                + "OR label CONTAINS 'dana@brightloop.io'")).firstMatch
        XCTAssertTrue(suggestion.appears(timeout: 10), "a contact is suggested")
        suggestion.click()
        XCTAssertTrue(chip(app, "dana@brightloop.io").appears(timeout: 5), "picked: a chip")

        element(app, "calendarEditorTitle").click()
        element(app, "calendarEditorTitle").typeText("Chip check")
        save(app)
        let dontSend = app.buttons["Don't send"].firstMatch
        XCTAssertTrue(dontSend.appears(timeout: 5), "the guest prompt: the chips are the guests")
        dontSend.click()
        XCTAssertTrue(waitFor(app, "Chip check", count: 1))
    }

    func testOwnEventsMenuAndMeetLink() {
        let app = launch()
        openEditor(app)
        let title = element(app, "calendarEditorTitle")
        title.click()
        title.typeText("Meet check")
        element(app, "calendarEditorMeet").click()
        XCTAssertTrue(element(app, "calendarEditorMeetAdded").appears(timeout: 5), "Meet added, made on save")
        save(app)
        XCTAssertTrue(waitFor(app, "Meet check", count: 1))

        let event = events(app, titled: "Meet check").firstMatch
        event.rightClick()
        for item in ["Open", "Edit event", "Delete event"] {
            XCTAssertTrue(app.menuItems[item].appears(timeout: 5), "\(item) is in the menu")
            XCTAssertTrue(app.menuItems[item].isEnabled, "\(item): the organizer's")
        }
        XCTAssertFalse(app.menuItems["Yes"].exists, "not an invitation")
        app.menuItems["Open"].click()
        XCTAssertTrue(element(app, "calendarEventPopover").appears(timeout: 5), "Open: the popover")
        // The demo, as Google, answers "pending" and has the link on the
        // next read: the panel reads it again without a refresh.
        XCTAssertTrue(element(app, "calendarPopoverJoin").appears(timeout: 20), "Join with Google Meet")
        app.typeKey(.escape, modifierFlags: [])
    }

    /// A Zoom link pasted in the place: the editor previews its join
    /// button, the event's details show "Join with Zoom". Invented link.
    func testPastedZoomLinkGetsAJoinButton() {
        let app = launch()
        openEditor(app)
        let title = element(app, "calendarEditorTitle")
        title.click()
        title.typeText("Zoom check")
        let place = element(app, "calendarEditorLocation")
        place.click()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("https://zoom.us/j/1234567890", forType: .string)
        place.typeKey("v", modifierFlags: .command)
        let preview = element(app, "calendarEditorLocationJoin")
        XCTAssertTrue(preview.appears(timeout: 5), "the join preview under the place")
        XCTAssertTrue(preview.label.contains("Join with Zoom"), preview.label)
        save(app)
        XCTAssertTrue(waitFor(app, "Zoom check", count: 1))
        events(app, titled: "Zoom check").firstMatch.doubleClick()
        XCTAssertTrue(element(app, "calendarEventPopover").appears(timeout: 5))
        let join = element(app, "calendarPopoverPastedJoin")
        XCTAssertTrue(join.appears(timeout: 5), "Join with Zoom in the details")
        XCTAssertTrue(join.label.contains("Join with Zoom"), join.label)
        XCTAssertFalse(element(app, "calendarPopoverJoin").exists, "no Meet conference on it")
        app.typeKey(.escape, modifierFlags: [])
    }
}
