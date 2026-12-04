import AppKit
import XCTest

/// The toolbar's sidebar button and ⌃⌘S both hide and show the sidebar.
final class SidebarToggleUITests: XCTestCase {
    private func gone(_ element: XCUIElement) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while element.exists, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return !element.exists
    }

    func testButtonAndShortcutToggleSidebar() {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()

        let button = app.buttons["sidebarToggle"].firstMatch
        let starred = app.descendants(matching: .any)
            .matching(identifier: "sidebar.starred").firstMatch
        XCTAssertTrue(button.appears(timeout: 10), "sidebar button must exist")

        // The sidebar starts hidden.
        XCTAssertFalse(starred.exists)
        XCTAssertEqual(button.label, "Show Sidebar")
        button.click()
        XCTAssertTrue(starred.appears(timeout: 5), "click must show the sidebar")
        XCTAssertEqual(button.label, "Hide Sidebar")
        button.click()
        XCTAssertTrue(gone(starred), "click must hide the sidebar")

        app.typeKey("s", modifierFlags: [.control, .command])
        XCTAssertTrue(starred.appears(timeout: 5), "⌃⌘S must show the sidebar")
        app.typeKey("s", modifierFlags: [.control, .command])
        XCTAssertTrue(gone(starred), "⌃⌘S must hide the sidebar")
    }
}
