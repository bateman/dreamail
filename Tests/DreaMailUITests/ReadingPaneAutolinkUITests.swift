import XCTest

/// A web address and an e-mail address written as plain text in an HTML
/// message are links in the reading pane, as in Gmail: blue, underlined,
/// clickable. Demo t14 is a review invitation with no `<a>` around them.
/// The links are not clicked: that would open the browser or a compose
/// window outside the test.
final class ReadingPaneAutolinkUITests: XCTestCase {
    private let account = "you@example.com"

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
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

    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// t14 is near the bottom of the Inbox (only t15 is older), below the list's first screen.
    /// The wheel goes to a fixed point over the list (where t1 sits at
    /// launch), never to a row: a row scrolled out of view, or not yet laid
    /// out, has no hit point.
    private func openT14(_ app: XCUIApplication) {
        let back = app.buttons.matching(identifier: "compactBackButton").firstMatch
        if back.exists { back.click() }
        let anchor = element("threadRow.\(account):t1", in: app)
        XCTAssertTrue(anchor.appears(timeout: 10))
        XCTAssertTrue(UITestWait.until(5) { anchor.isHittable }, "the t1 row is on screen")
        let window = app.windows.firstMatch
        let frame = anchor.frame
        let overList = window.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY))
        let row = element("threadRow.\(account):t14", in: app)
        var tries = 0
        while !(row.exists && row.isHittable), tries < 30 {
            overList.scroll(byDeltaX: 0, deltaY: -300)
            tries += 1
        }
        XCTAssertTrue(row.exists && row.isHittable, "the t14 row is on screen")
        row.click()
    }

    /// A WebKit link exposes its text as the title; its label is empty.
    private func link(containing text: String, in app: XCUIApplication) -> XCUIElement {
        app.webViews.links.matching(
            NSPredicate(format: "title CONTAINS %@ OR label CONTAINS %@", text, text)).firstMatch
    }

    func testBareAddressesInHTMLBodyAreLinks() {
        let app = launch()
        openT14(app)

        let web = link(containing: "reviews.example.com/review-invitation/", in: app)
        XCTAssertTrue(web.appears(timeout: 10), "the bare web address is a link")
        XCTAssertTrue(UITestWait.until(5) { web.isHittable }, "the web link can be clicked")

        let mail = link(containing: "editor@journal.example.com", in: app)
        XCTAssertTrue(mail.appears(timeout: 5), "the bare e-mail address is a link")
        XCTAssertTrue(UITestWait.until(5) { mail.isHittable }, "the e-mail link can be clicked")
    }
}
