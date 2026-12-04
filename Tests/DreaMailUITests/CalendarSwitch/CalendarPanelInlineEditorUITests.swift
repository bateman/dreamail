import XCTest

/// The event editor in the Calendar panel (DEC-129), on the demo's
/// calendars (the fake transport keeps writes in memory for the app's run,
/// never the network). Needs `DREAMAIL_CALENDAR=YES`: CI's Calendar UI job
/// only.
///
/// - "+" opens the editor in the panel, in place of the day, with close and
///   expand; expand moves it to the large editor with what was typed.
/// - Close, Esc and Cancel ask "Discard unsaved changes?" only after a
///   change.
/// - The panel is at least as wide as the editor.
/// - On the demo's daily series: its rule in words, the "Event time zone"
///   dialog, another calendar for the whole series ("All events" only).
final class CalendarPanelInlineEditorUITests: XCTestCase {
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

    private func text(_ element: XCUIElement) -> String {
        element.value as? String ?? element.label
    }

    private func openPanel(_ app: XCUIApplication) {
        app.buttons.matching(identifier: "calendarPanelButton").firstMatch.click()
        XCTAssertTrue(element(app, "calendarPanel").appears(timeout: 5), "the panel opened")
        XCTAssertTrue(waitFor(app, "Design review", count: 1), "the demo day is in")
        XCTAssertTrue(waitFor(app, "Team sync", count: 1), "the team calendar is in")
    }

    /// "+": the editor in the panel, the day view gone.
    private func create(_ app: XCUIApplication) {
        element(app, "calendarPanelCreate").click()
        XCTAssertTrue(element(app, "calendarPanelEditor").appears(timeout: 5), "the editor in the panel")
        XCTAssertTrue(element(app, "calendarEventEditor").exists)
        XCTAssertFalse(element(app, "calendarPanelGrid").exists, "in place of the day")
    }

    private func type(_ app: XCUIApplication, into id: String, _ value: String) {
        let field = element(app, id)
        XCTAssertTrue(field.appears(timeout: 5), id)
        field.click()
        field.typeText(value)
    }

    private func dayIsBack(_ app: XCUIApplication) -> Bool {
        UITestWait.until(5) {
            !self.element(app, "calendarEventEditor").exists && self.element(app, "calendarPanelGrid").exists
        }
    }

    func testTheEditorOpensInThePanelAndExpandsAsTyped() {
        let app = launch()
        openPanel(app)
        create(app)
        let panel = element(app, "calendarPanel").frame
        let editor = element(app, "calendarEventEditor").frame
        XCTAssertGreaterThanOrEqual(editor.minX, panel.minX - 1, "inside the panel, not a sheet")
        XCTAssertLessThanOrEqual(editor.maxX, panel.maxX + 1)
        XCTAssertTrue(element(app, "calendarEditorClose").exists, "close")
        XCTAssertTrue(element(app, "calendarEditorExpand").exists, "expand")
        type(app, into: "calendarEditorTitle", "Inline planning")
        type(app, into: "calendarEditorLocation", "Room 4")

        element(app, "calendarEditorExpand").click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.appears(timeout: 5), "the large editor")
        // The sheet's node is in the tree a moment before its content (on
        // CI, 70 ms after it the sheet still had no children): wait for the
        // field inside it, never a single look.
        XCTAssertTrue(sheet.descendants(matching: .any).matching(identifier: "calendarEditorTitle").firstMatch
            .appears(timeout: 5), "the editor in the sheet")
        XCTAssertTrue(element(app, "calendarEventEditor").exists)
        XCTAssertTrue(UITestWait.until(5) { !self.element(app, "calendarPanelEditor").exists },
                      "no longer in the panel")
        XCTAssertEqual(text(element(app, "calendarEditorTitle")), "Inline planning", "what was typed goes along")
        XCTAssertEqual(text(element(app, "calendarEditorLocation")), "Room 4")
        XCTAssertFalse(element(app, "calendarEditorExpand").exists, "already expanded")

        let save = element(app, "calendarEditorSave")
        XCTAssertTrue(UITestWait.until(5) { save.isEnabled })
        save.click()
        XCTAssertTrue(waitFor(app, "Inline planning", count: 1), "saved from the large editor")
    }

    func testClosingAsksOnlyAfterAChange() {
        let app = launch()
        openPanel(app)
        // Nothing typed: close goes back to the day at once.
        create(app)
        element(app, "calendarEditorClose").click()
        XCTAssertFalse(element(app, "calendarDiscardConfirm").exists, "no question without a change")
        XCTAssertTrue(dayIsBack(app), "the day again")

        // Typed, then Esc: Gmail's question; Cancel keeps editing.
        create(app)
        type(app, into: "calendarEditorTitle", "Draft only")
        app.typeKey(.escape, modifierFlags: [])
        let discard = element(app, "calendarDiscardConfirm")
        XCTAssertTrue(discard.appears(timeout: 5), "Discard unsaved changes?")
        element(app, "calendarDiscardKeep").click()
        XCTAssertTrue(UITestWait.until(5) { !discard.exists })
        XCTAssertEqual(text(element(app, "calendarEditorTitle")), "Draft only", "still editing, nothing lost")

        // Close, then Discard: the day, nothing written.
        element(app, "calendarEditorClose").click()
        XCTAssertTrue(discard.appears(timeout: 5))
        discard.click()
        XCTAssertTrue(dayIsBack(app))
        XCTAssertEqual(events(app, titled: "Draft only").count, 0, "nothing saved")

        // Cancel asks too.
        create(app)
        type(app, into: "calendarEditorTitle", "Another draft")
        element(app, "calendarEditorCancel").click()
        XCTAssertTrue(discard.appears(timeout: 5), "Cancel asks as well")
        discard.click()
        XCTAssertTrue(dayIsBack(app))
    }

    /// Closing the panel or the window over an editor with changes asks
    /// the same question: the panel's button, ⌥⌘K and ⌘W.
    func testClosingThePanelOrTheWindowAsksAfterAChange() {
        let app = launch()
        openPanel(app)
        create(app)
        type(app, into: "calendarEditorTitle", "Unsaved plan")
        let toggle = app.buttons.matching(identifier: "calendarPanelButton").firstMatch
        let discard = element(app, "calendarDiscardConfirm")
        let keep = element(app, "calendarDiscardKeep")

        toggle.click()
        XCTAssertTrue(discard.appears(timeout: 5), "the panel's button asks first")
        keep.click()
        XCTAssertTrue(UITestWait.until(5) { !discard.exists })
        XCTAssertTrue(element(app, "calendarPanel").exists, "kept: the panel stays")
        XCTAssertEqual(text(element(app, "calendarEditorTitle")), "Unsaved plan", "nothing lost")

        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(discard.appears(timeout: 5), "⌥⌘K asks first")
        keep.click()
        XCTAssertTrue(UITestWait.until(5) { !discard.exists })

        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(discard.appears(timeout: 5), "⌘W asks first")
        keep.click()
        XCTAssertTrue(UITestWait.until(5) { !discard.exists })
        XCTAssertTrue(app.windows.firstMatch.exists, "kept: the window stays")
        XCTAssertTrue(element(app, "calendarPanel").exists)

        toggle.click()
        XCTAssertTrue(discard.appears(timeout: 5))
        discard.click()
        XCTAssertTrue(UITestWait.until(5) { !self.element(app, "calendarPanel").exists }, "discarded: closed")
        XCTAssertEqual(events(app, titled: "Unsaved plan").count, 0, "nothing saved")
    }

    /// The panel's narrowest width holds the editor: every field inside it.
    func testThePanelIsWideEnoughForTheEditor() {
        let app = launch()
        openPanel(app)
        let panel = element(app, "calendarPanel").frame
        XCTAssertGreaterThanOrEqual(panel.width, 339, "340 pt at least")
        create(app)
        for id in ["calendarEditorTitle", "calendarEditorDate", "calendarEditorStart", "calendarEditorEnd",
                   "calendarEditorZone", "calendarEditorRepeat", "calendarEditorGuests", "calendarEditorMeet",
                   "calendarEditorLocation", "calendarEditorDescription", "calendarEditorCalendar",
                   "calendarEditorCancel", "calendarEditorSave"] {
            let field = element(app, id)
            XCTAssertTrue(field.appears(timeout: 5), id)
            XCTAssertGreaterThanOrEqual(field.frame.minX, panel.minX - 1, "\(id) starts in the panel")
            XCTAssertLessThanOrEqual(field.frame.maxX, panel.maxX + 1, "\(id) is not cut")
        }
        element(app, "calendarEditorClose").click()
        XCTAssertTrue(dayIsBack(app))
    }

    func testASeriesSaysItsRuleAndChangesZoneAndCalendarAsAWhole() {
        let app = launch()
        openPanel(app)
        let standUp = events(app, titled: "Daily stand-up").firstMatch
        XCTAssertTrue(standUp.appears(timeout: 10))
        standUp.doubleClick()
        XCTAssertTrue(element(app, "calendarEventPopover").appears(timeout: 5), "the stand-up's details")
        element(app, "calendarPopoverEdit").click()
        XCTAssertTrue(element(app, "calendarPanelEditor").appears(timeout: 5), "edited in the panel")

        // The rule in words, once the series is read; the menu can change it.
        let repeatMenu = element(app, "calendarEditorRepeat")
        XCTAssertTrue(UITestWait.until(10) { self.text(repeatMenu) == "Daily" },
                      "the series' rule: \(text(repeatMenu))")
        XCTAssertTrue(repeatMenu.isEnabled, "the organizer can change how it repeats")

        // Its zone: Google Calendar's "Event time zone" dialog.
        let zone = element(app, "calendarEditorZone")
        XCTAssertTrue(zone.isEnabled, "a series' zone can be changed")
        zone.click()
        XCTAssertTrue(element(app, "calendarZoneDialog").appears(timeout: 5), "Event time zone")
        XCTAssertEqual(text(element(app, "calendarZoneDialogNote")),
                       "A repeated event has to start and end in the same time zone")
        XCTAssertTrue(element(app, "calendarZoneDialogCurrent").exists, "Use current time zone")
        let field = element(app, "calendarZoneDialogField")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("Asia/Tokyo")
        element(app, "calendarZoneDialogOK").click()
        XCTAssertTrue(UITestWait.until(5) { !self.element(app, "calendarZoneDialog").exists })
        XCTAssertTrue(zone.label.contains("Asia/Tokyo"), "the new zone: \(zone.label)")

        // Another calendar of the account: the whole series goes.
        let calendarMenu = element(app, "calendarEditorCalendar")
        XCTAssertTrue(calendarMenu.isEnabled, "the organizer moves the series")
        calendarMenu.click()
        let side = app.menuItems["Side project"]
        XCTAssertTrue(side.appears(timeout: 5), "a writable calendar of the same account")
        XCTAssertFalse(app.menuItems["Team"].exists, "never a read-only one")
        side.click()

        let saveButton = element(app, "calendarEditorSave")
        XCTAssertTrue(UITestWait.until(5) { saveButton.isEnabled })
        saveButton.click()
        let all = element(app, "calendarScopeAll")
        XCTAssertTrue(all.appears(timeout: 10), "the series question")
        XCTAssertFalse(element(app, "calendarScopeThis").exists, "a calendar is the whole series'")
        XCTAssertFalse(element(app, "calendarScopeFollowing").exists)
        all.click()
        XCTAssertTrue(UITestWait.until(15) { self.events(app, titled: "Daily stand-up").count == 0 },
                      "moved to a calendar this panel does not show")
        XCTAssertFalse(element(app, "calendarPanelWriteMessage").exists, "no error")
    }
}
