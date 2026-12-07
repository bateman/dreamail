import AppKit
import XCTest

/// Ask AI sits in its own circle left of Calendar's, and ⌥⌘M / ⌥⌘P toggle
/// Ask AI and Contacts; the View menu names each panel with a fixed title.
final class PanelShortcutsUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_CALENDAR"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func testAskAIButtonIsLeftOfCalendarAndShortcutsToggle() {
        let app = launch()
        let ask = app.buttons["askAIButton"].firstMatch
        let cal = app.buttons["calendarPanelButton"].firstMatch
        XCTAssertTrue(ask.appears(timeout: 10) && cal.appears(timeout: 5))
        XCTAssertLessThan(ask.frame.maxX, cal.frame.minX + 1, "Ask AI is left of Calendar")
        XCTAssertEqual(ask.frame.midY, cal.frame.midY, accuracy: 2)
        XCTAssertEqual(ask.value as? String, "off")
        app.typeKey("m", modifierFlags: [.command, .option])
        XCTAssertTrue(NSPredicate(format: "value == 'on'").evaluate(with: ask) || ask.waitForExistence(timeout: 2))
        XCTAssertEqual(ask.value as? String, "on", "⌥⌘M opens Ask AI")
        shot(app, "askAI-open")
        app.typeKey("p", modifierFlags: [.command, .option])
        XCTAssertTrue(app.descendants(matching: .any)["contactsPanel"].appears(timeout: 5), "⌥⌘P opens Contacts")
        app.typeKey("p", modifierFlags: [.command, .option])
    }

    func testViewMenuHasFixedPanelTitles() {
        let app = launch()
        app.menuBars.menuBarItems["View"].click()
        for title in ["Calendar", "Ask AI", "Contacts"] {
            XCTAssertTrue(app.menuBars.menuItems[title].exists, "View ▸ \(title)")
        }
        XCTAssertFalse(app.menuBars.menuItems["Show Calendar"].exists)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "view-menu"
        a.lifetime = .keepAlways
        add(a)
        app.typeKey(.escape, modifierFlags: [])
    }
}
