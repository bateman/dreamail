import XCTest

/// "Create event" from a message (PR 6 of the Calendar side panel plan,
/// §11), with the demo's mail and calendars: the fake transport keeps what
/// is written in memory for the app's run, never the network. Needs
/// `DREAMAIL_CALENDAR=YES`: CI's Calendar UI job only.
///
/// Demo t1 ("Re: Design review Monday", from Dana to the user): the More
/// menu offers "Create event"; it opens the panel (closed, its cache empty) on the
/// full editor, prefilled with the subject without "Re:", the message's
/// text and no guest. Cancel writes nothing; Save asks no guest prompt
/// (no guests), then the event is on the panel's day.
final class CalendarCreateFromMessageUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-readingPaneHidden", "NO",
                                "-threadOpenStyle", "readingPane"]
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

    private func text(_ element: XCUIElement) -> String {
        element.value as? String ?? element.label
    }

    private func events(_ app: XCUIApplication, titled title: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: "calendarEvent")
            .matching(NSPredicate(format: "label BEGINSWITH %@", title + ","))
    }

    private func openMessage(_ app: XCUIApplication) {
        let back = app.buttons.matching(identifier: "compactBackButton").firstMatch
        if back.exists { back.click() }
        let row = element(app, "threadRow.you@example.com:t1")
        XCTAssertTrue(row.appears(timeout: 10))
        row.click()
        XCTAssertTrue(element(app, "threadSubject").appears(timeout: 5))
    }

    private func createEvent(_ app: XCUIApplication) {
        let more = element(app, "messageHeaderMore")
        XCTAssertTrue(more.appears(timeout: 5))
        XCTAssertTrue(UITestWait.until(5) { more.isHittable }, "More can be clicked")
        more.click()
        let item = element(app, "messageMenu.createEvent")
        XCTAssertTrue(item.appears(timeout: 5), "Create event is in the More menu")
        item.click()
        XCTAssertTrue(element(app, "calendarPanel").appears(timeout: 5), "the panel opened")
        XCTAssertTrue(element(app, "calendarEventEditor").appears(timeout: 10), "the full editor")
    }

    func testCreateEventFromAMessage() {
        let app = launch()
        // Never set `calendarPanelShown` by argument: it would override what
        // "Create event" writes. A UI-test launch clears it
        // (`UITestLaunchDefaults`): the panel is closed and has never been
        // opened in this run, so the demo's calendar cache is empty and the
        // first "Create event" waits for the panel's first refresh (the
        // cold path of `takeMessageEvent`).
        XCTAssertFalse(element(app, "calendarPanel").exists, "closed at launch")
        openMessage(app)
        createEvent(app)

        XCTAssertEqual(text(element(app, "calendarEditorTitle")), "Design review Monday",
                       "the subject without Re:")
        XCTAssertTrue(text(element(app, "calendarEditorDescription"))
            .hasPrefix("Thanks for sending the mockups over"), "the message's text")
        // Guests are chips now (Gmail's "Add guests"); the field itself is empty.
        XCTAssertFalse(element(app, "addressChip.Guests.dana@brightloop.io").exists,
                       "a received message gives no guests (DEC-169)")
        XCTAssertFalse(element(app, "addressChip.Guests.you@example.com").exists)
        XCTAssertEqual(text(element(app, "calendarEditorGuests")), "")
        XCTAssertFalse(element(app, "calendarEditorNotice").exists, "not an encrypted message")

        // Cancel: nothing written.
        element(app, "calendarEditorCancel").click()
        XCTAssertTrue(UITestWait.until(5) { !self.element(app, "calendarEventEditor").exists })
        XCTAssertEqual(events(app, titled: "Design review Monday").count, 0)
        // The panel closed again, so the second "Create event" starts from
        // the layout of the first: with the panel open, CI lost the click on
        // More (the panel narrows or covers the conversation's trailing
        // side, where More sits). It also checks that the item reopens it.
        app.buttons.matching(identifier: "calendarPanelButton").firstMatch.click()
        XCTAssertTrue(UITestWait.until(5) { !self.element(app, "calendarPanel").exists }, "the panel closed")

        // Again, now saved: no guests, so no guest prompt (the prompt is
        // covered by the panel's own edit tests).
        createEvent(app)
        let save = element(app, "calendarEditorSave")
        XCTAssertTrue(UITestWait.until(5) { save.isEnabled }, "Save is enabled")
        save.click()
        XCTAssertFalse(element(app, "calendarPromptDontSend").exists, "no guests, no prompt")
        XCTAssertTrue(UITestWait.until(10) { self.events(app, titled: "Design review Monday").count == 1 },
                      "the event is on the panel's day")
    }
}
