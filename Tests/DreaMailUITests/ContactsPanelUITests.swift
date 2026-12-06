import XCTest

/// The Contacts panel (K3): the rail button above the gear, the panel with
/// its two sections over the demo's fictional contacts (example.com), the
/// search, and a row opening a new message to the address. Demo inbox.
final class ContactsPanelUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-readingPaneHidden", "NO",
                                "-sidebarHidden", "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        app.activate()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func attachScreenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testButtonSitsAboveTheGear() {
        let app = launch()
        let contacts = app.buttons.matching(identifier: "accountRail.contacts").firstMatch
        let gear = app.buttons.matching(identifier: "accountRail.settings").firstMatch
        XCTAssertTrue(contacts.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(contacts.frame.maxY, gear.frame.minY + 1, "above the gear")
        XCTAssertEqual(contacts.frame.midX, gear.frame.midX, accuracy: 2)
        // With Chat's button present (the Chat job's build) Contacts is above it.
        let chat = app.buttons.matching(identifier: "accountRail.chat").firstMatch
        if chat.exists { XCTAssertLessThanOrEqual(contacts.frame.maxY, chat.frame.minY + 1, "above Chat") }
    }

    func testPanelSectionsSearchAndRowOpensCompose() {
        let app = launch()
        let button = app.buttons.matching(identifier: "accountRail.contacts").firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.click()
        XCTAssertTrue(element(app, "contactsPanel").waitForExistence(timeout: 5), "the panel opened")
        let sam = element(app, "contactsPanel.row.sam.saved@example.com")
        XCTAssertTrue(sam.waitForExistence(timeout: 10), "a saved contact is listed")
        XCTAssertTrue(element(app, "contactsPanel.section.Contacts").exists)
        XCTAssertTrue(element(app, "contactsPanel.section.Other contacts").exists)
        let olive = element(app, "contactsPanel.row.olive.other@example.com")
        XCTAssertTrue(olive.exists, "an other contact is listed")
        XCTAssertLessThan(sam.frame.minY, olive.frame.minY, "saved before other")
        attachScreenshot(app, "contacts-panel")

        let search = app.textFields.matching(identifier: "contactsPanel.search").firstMatch
        XCTAssertTrue(search.exists)
        search.click()
        search.typeText("ROBIN")
        XCTAssertTrue(element(app, "contactsPanel.row.robin.contact@example.com").waitForExistence(timeout: 5))
        XCTAssertTrue(UITestWait.until { !sam.exists && !olive.exists }, "search filters the rows")
        attachScreenshot(app, "contacts-panel-search")

        element(app, "contactsPanel.row.robin.contact@example.com").click()
        let chip = element(app, "addressChip.To.robin.contact@example.com")
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "compose opened with the address in To")
        attachScreenshot(app, "contacts-panel-compose")
    }

    func testEscClearsTheSearchThenClosesThePanel() {
        let app = launch()
        let button = app.buttons.matching(identifier: "accountRail.contacts").firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.click()
        let search = app.textFields.matching(identifier: "contactsPanel.search").firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.click()
        search.typeText("sam")
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        XCTAssertTrue(UITestWait.until { (search.value as? String ?? "").isEmpty }, "first Esc clears the search")
        XCTAssertTrue(element(app, "contactsPanel").exists)
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        XCTAssertTrue(UITestWait.until { !self.element(app, "contactsPanel").exists }, "second Esc closes it")
    }
}
