import XCTest

/// A new message keeps its whole bottom bar (format bar, Send) inside the
/// floating card when a tall rendered Gmail signature is shown: a
/// fixed-height signature block used to push the footer below the card's
/// edge, where it was clipped. `DREAMAIL_DEMO_SIGNATURE=long` gives the demo
/// account a signature past the block's height limit.
final class ComposeFooterUITests: XCTestCase {
    private let gmailName = "you@example.com"

    private func launchDemo() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchEnvironment["DREAMAIL_DEMO_SIGNATURE"] = "long"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-readingPaneHidden", "NO"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    /// Picks the Gmail signature once it has arrived (the launch refresh
    /// runs in the background).
    private func chooseGmailSignature(_ app: XCUIApplication) {
        let button = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'compose.signature' OR label == 'Insert signature'")).firstMatch
        XCTAssertTrue(button.appears(timeout: 5))
        let deadline = Date().addingTimeInterval(15)
        repeat {
            button.click()
            if app.menuItems[gmailName].appears(timeout: 2) {
                app.menuItems[gmailName].click()
                return
            }
            app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        } while Date() < deadline
        XCTFail("the Gmail signature should be in the menu")
    }

    /// Whether `element` lies inside `card` vertically (1 pt of rounding).
    private func inside(_ element: XCUIElement, _ card: XCUIElement) -> Bool {
        element.exists && element.frame.minY >= card.frame.minY - 1
            && element.frame.maxY <= card.frame.maxY + 1
    }

    func testNewMessageKeepsFooterWithTallSignature() {
        let app = launchDemo()
        let thread = app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:t1").firstMatch
        XCTAssertTrue(thread.appears(timeout: 10))
        app.typeKey("c", modifierFlags: [])
        let card = app.descendants(matching: .any).matching(identifier: "composeCard").firstMatch
        XCTAssertTrue(card.appears(timeout: 5), "a new message opens the floating card")

        chooseGmailSignature(app)
        let block = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'compose.richSignature' OR label == 'Signature'")).firstMatch
        XCTAssertTrue(block.appears(timeout: 5), "the rendered signature is shown")

        let send = card.buttons.matching(NSPredicate(format: "label == 'Send'")).firstMatch
        let bold = card.descendants(matching: .any).matching(identifier: "composeFormat.bold").firstMatch
        // The block grows once its page has measured itself.
        XCTAssertTrue(send.appears(timeout: 5), "Send is in the card")
        XCTAssertTrue(bold.appears(timeout: 5), "the format bar is in the card")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(UITestWait.until(5) { self.inside(send, card) && self.inside(bold, card) },
                      "the footer must stay inside the card: send \(send.frame), bold \(bold.frame), "
                      + "signature \(block.frame), card \(card.frame)")
        XCTAssertTrue(send.isHittable, "Send can be clicked")

        // The floating card's header: minimize and close.
        XCTAssertTrue(card.buttons.matching(NSPredicate(format: "label == 'Minimize'"))
            .firstMatch.exists, "the header has Minimize")
        XCTAssertTrue(card.buttons.matching(NSPredicate(
            format: "label == 'Close' OR label == 'Save draft and close'")).firstMatch.exists,
                      "the header has Close")
    }
}
