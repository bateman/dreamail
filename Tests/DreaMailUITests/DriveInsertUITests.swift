import XCTest

/// "Insert files using Drive" in compose, as Gmail on the web (DEC-210),
/// against the demo's fake Drive: pick a file, insert it as a link, and at
/// Send share it with a recipient who has no access.
final class DriveInsertUITests: XCTestCase {
    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func testInsertLinkThenShareAndSend() {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchEnvironment["DREAMAIL_UI_TEST_WINDOW_WIDTH"] = "1024"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-readingPaneHidden", "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        XCTAssertTrue(element("threadRow.you@example.com:t1", in: app).appears(timeout: 10))

        app.typeKey("c", modifierFlags: [])
        let to = app.textFields.matching(identifier: "addressField.To").firstMatch
        XCTAssertTrue(to.appears(timeout: 5))
        to.click()
        to.typeText("ada@example.com,")
        XCTAssertTrue(element("addressChip.To.ada@example.com", in: app).appears(timeout: 5))

        // The Drive button, or the same tool under "⋮" in a narrow card.
        let drive = element("compose.drive", in: app)
        if drive.appears(timeout: 3) {
            drive.click()
        } else {
            element("compose.moreTools", in: app).click()
            app.menuItems["Insert files using Drive"].click()
        }
        let budget = element("driveInsertFile.Budget 2026", in: app)
        XCTAssertTrue(budget.appears(timeout: 5), "Recent lists the demo's files")
        XCTAssertTrue(app.staticTexts["Today"].exists, "Recent is grouped by day")
        let insert = element("driveInsertConfirm", in: app)
        XCTAssertFalse(insert.isEnabled, "Insert waits for a file")
        budget.click()
        XCTAssertTrue(insert.isEnabled)
        // A Sheet goes in as a link only: "Attachment" greys out, "Drive link"
        // stays active and selected (Gmail).
        let link = app.radioButtons["Drive link"], attachment = app.radioButtons["Attachment"]
        XCTAssertTrue(link.appears(timeout: 5))
        XCTAssertTrue(link.isEnabled, "Drive link stays active")
        XCTAssertTrue(link.isSelected || (link.value as? Int) == 1,
                      "Drive link is the choice: \(String(describing: link.value)) / \(String(describing: attachment.value))")
        XCTAssertFalse(attachment.isEnabled, "Attachment is greyed out for a Sheet")
        insert.click()
        XCTAssertTrue(UITestWait.until(5) { !insert.exists }, "the picker closes")

        let byId = app.textViews.matching(identifier: "compose.body").firstMatch
        let body = byId.exists ? byId : app.textViews.firstMatch
        XCTAssertTrue(UITestWait.until(5) { ((body.value as? String) ?? "").contains("Budget 2026") },
                      "the body links the file: \((body.value as? String) ?? "")")

        // Twice: the second Send waits with the first, it never skips the check.
        app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: .command)
        app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: .command)
        let recipients = element("driveShareRecipients", in: app)
        XCTAssertTrue(recipients.appears(timeout: 5), "Send asks before sending to someone without access")
        let card = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN {'composeCard', 'composeInline'}")).firstMatch
        XCTAssertTrue(card.exists, "nothing is sent before the choice")
        let text = (recipients.value as? String) ?? recipients.label
        XCTAssertTrue(text.contains("ada@example.com"), text)
        element("driveShareConfirm", in: app).click()

        let compose = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN {'composeCard', 'composeInline'}")).firstMatch
        XCTAssertTrue(UITestWait.until(10) { !compose.exists }, "shared, then sent")
    }
}
