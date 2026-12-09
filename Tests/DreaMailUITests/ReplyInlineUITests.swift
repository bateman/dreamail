import XCTest

/// Gmail web: reply and forward from an open conversation open inside it,
/// in the reading pane and in the full conversation view alike.
/// Regression (owner, 2026-12-09): the inline card was placed from the
/// mailbox host but drawn in an overlay that also spans the account rail,
/// so it sat that far left, over the thread list, and read as the floating
/// window; forwards always floated.
final class ReplyInlineUITests: XCTestCase {
    private func launchDemo() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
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

    private func row(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:t2").firstMatch
    }

    private func inlineCard(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "composeInline").firstMatch
    }

    /// Opens t2 and returns the subject, whose leading edge is the
    /// conversation's.
    private func openConversation(_ app: XCUIApplication) -> XCUIElement {
        XCTAssertTrue(row(app).appears(timeout: 10))
        row(app).click()
        let subject = app.staticTexts.matching(identifier: "threadSubject").firstMatch
        XCTAssertTrue(subject.appears(timeout: 5))
        return subject
    }

    /// The card opens inline, inside the conversation's column.
    private func assertInline(_ app: XCUIApplication, subject: XCUIElement,
                              _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let card = inlineCard(app)
        XCTAssertTrue(card.appears(timeout: 5), "\(what) should open inline", file: file, line: line)
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(identifier: "composeCard").firstMatch.exists,
                       "\(what) should not float", file: file, line: line)
        // The pane's 12 pt gutter against the subject's own inset: the card
        // never starts left of the conversation column.
        XCTAssertGreaterThanOrEqual(card.frame.minX, subject.frame.minX - 40,
                                    "\(what): the card should sit in the conversation",
                                    file: file, line: line)
    }

    /// Not over the list: the card starts right of the list's rows. A
    /// narrow host screen shows the compact layout, with no list beside it.
    private func assertClearOfList(_ app: XCUIApplication, _ what: String) {
        let list = row(app)
        guard list.exists, list.frame.width > 0 else { return }
        XCTAssertGreaterThanOrEqual(inlineCard(app).frame.minX, list.frame.maxX - 1,
                                    "\(what) should not cover the thread list")
    }

    private func close(_ app: XCUIApplication) {
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(inlineCard(app).waitForNonExistence(timeout: 5), "Esc should close the reply")
    }

    func testReplyAndForwardOpenInlineInReadingPane() {
        let app = launchDemo()
        let subject = openConversation(app)

        let reply = app.buttons.matching(NSPredicate(format: "label == 'Reply'")).firstMatch
        XCTAssertTrue(reply.appears(timeout: 5))
        reply.click()
        assertInline(app, subject: subject, "Reply")
        assertClearOfList(app, "Reply")
        close(app)

        if row(app).exists { row(app).click() }
        app.typeKey("f", modifierFlags: [])
        assertInline(app, subject: subject, "Forward")
        assertClearOfList(app, "Forward")
    }

    func testReplyAndForwardOpenInlineInFocusView() {
        let app = launchDemo()
        _ = openConversation(app)
        let focus = app.buttons.matching(NSPredicate(format: "label == 'Focus Conversation'")).firstMatch
        XCTAssertTrue(focus.appears(timeout: 5))
        focus.click()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == 'Exit Focus'"))
            .firstMatch.appears(timeout: 5))
        let subject = app.staticTexts.matching(identifier: "threadSubject").firstMatch
        XCTAssertTrue(subject.appears(timeout: 5))

        app.typeKey("r", modifierFlags: [])
        assertInline(app, subject: subject, "Reply")
        close(app)

        app.typeKey("f", modifierFlags: [])
        assertInline(app, subject: subject, "Forward")
    }
}
