import AppKit
import XCTest

/// The Contacts panel (K3): the rail button above the gear, the panel with
/// its two sections over the demo's fictional contacts (example.com), the
/// search, and a row opening a new message to the address. Demo inbox.
final class ContactsPanelUITests: XCTestCase {
    private func launch(contactsError: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        if contactsError { app.launchEnvironment["DREAMAIL_DEMO_CONTACTS_ERROR"] = "1" }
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

    /// DEC-161: contacts' Google photos in the panel and beside their mail
    /// in the conversation (Sam Saved and Sam Taylor have one in
    /// `ContactsDemo`), initials for the others.
    func testContactPhotosInThePanelAndTheConversation() {
        let app = launch()
        app.buttons.matching(identifier: "accountRail.contacts").firstMatch.click()
        let sam = element(app, "contactsPanel.row.sam.saved@example.com")
        XCTAssertTrue(sam.waitForExistence(timeout: 10))
        XCTAssertTrue(UITestWait.until { self.headPixels(sam) > 20 }, "Sam Saved's photo in the panel")
        attachScreenshot(app, "contacts-panel-photos")
        element(app, "contactsPanel.close").click()
        XCTAssertTrue(UITestWait.until { !self.element(app, "contactsPanel").exists }, "the panel closed")

        let row = app.descendants(matching: .any).matching(identifier: "threadRow.you@example.com:t11").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        XCTAssertTrue(app.staticTexts.matching(identifier: "threadSubject").firstMatch.waitForExistence(timeout: 5))
        let message = element(app, "messageRowFrame")
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(UITestWait.until { self.headPixels(message) > 20 },
                      "Sam Taylor's photo beside his messages")
        attachScreenshot(app, "conversation-contact-photo")
    }

    /// Pixels of the demo portraits' head (`ChatDemo.portrait`): a pale,
    /// warm, barely saturated color no initial disc has.
    private func headPixels(_ element: XCUIElement) -> Int {
        guard let rep = NSBitmapImageRep(data: element.screenshot().pngRepresentation) else { return -1 }
        var count = 0
        for x in stride(from: 0, to: rep.pixelsWide, by: 1) {
            for y in 0..<rep.pixelsHigh {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if (0.04...0.14).contains(c.hueComponent), (0.08...0.22).contains(c.saturationComponent),
                   c.brightnessComponent > 0.9 { count += 1 }
            }
        }
        return count
    }

    /// A sync that stores nothing says why, in the panel and in Settings →
    /// Accounts: here Google answers as a project without the People API.
    func testASyncFailureIsSaidInThePanelAndSettings() {
        let app = launch(contactsError: true)
        app.buttons.matching(identifier: "accountRail.contacts").firstMatch.click()
        let notice = element(app, "contactsPanel.notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 10), "the empty panel says why")
        let text = (notice.value as? String ?? "") + notice.label
        XCTAssertTrue(text.contains("People API is not enabled"), text)
        XCTAssertFalse(element(app, "contactsPanel.noMatches").exists)
        attachScreenshot(app, "contacts-panel-sync-error")

        app.typeKey(",", modifierFlags: .command)
        let settings = app.windows.matching(NSPredicate(format: "title CONTAINS 'Settings'")).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        let row = settings.descendants(matching: .any).matching(identifier: "settings.contacts.syncError").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Settings → Accounts says it too")
        let shot = XCTAttachment(screenshot: settings.screenshot())
        shot.name = "settings-contacts-sync-error"
        shot.lifetime = .keepAlways
        add(shot)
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
