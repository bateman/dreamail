import XCTest

/// Help me write (A2) in a build with the AI switch on (`make ui-test
/// UI_AI=1`). The UI-test build answers with its fake model (DemoLLM): no
/// provider, no network. The prompt bar appears, Create fills the body,
/// Shorten replaces it, and Undo restores the first version.
final class HelpMeWriteUITests: XCTestCase {
    // DemoLLM's texts (the app's, not linked into this target).
    private let created = "Thanks for the update on the launch plan."
    private let shortened = "Hi Ada, the new timeline works. Revised budget by Friday."

    private func launchDemo() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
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

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func body(_ app: XCUIApplication) -> String {
        // As SignatureMenuUITests: the editor is not always found by its id.
        let byId = app.textViews.matching(identifier: "compose.body").firstMatch
        let view = byId.exists ? byId : app.textViews.firstMatch
        return view.exists ? view.value as? String ?? "" : ""
    }

    /// Kept in the result bundle even when the test passes: the CI's AI job
    /// uploads it, as a preview of each state.
    private func attachScreenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testCreateShortenAndUndoBetweenVersions() {
        let app = launchDemo()
        let thread = element(app, "threadRow.you@example.com:t1")
        XCTAssertTrue(thread.appears(timeout: 10))
        thread.click()
        app.typeKey("c", modifierFlags: [])
        XCTAssertTrue(element(app, "composeCard").appears(timeout: 5), "a new message opens")

        let open = element(app, "compose.ai")
        XCTAssertTrue(open.appears(timeout: 5), "the footer offers Help me write")
        open.click()
        let bar = element(app, "compose.helpMeWrite")
        XCTAssertTrue(bar.appears(timeout: 5), "the prompt bar appears")
        let prompt = element(app, "compose.helpMeWrite.prompt")
        XCTAssertTrue(prompt.appears(timeout: 5))
        prompt.click()
        prompt.typeText("Thank Ada for the launch plan and promise the budget by Friday")
        attachScreenshot(app, "help-me-write-prompt")

        element(app, "compose.helpMeWrite.create").click()
        XCTAssertTrue(UITestWait.until(10) { self.body(app).contains(self.created) },
                      "Create fills the body: \(body(app))")
        let first = body(app)
        XCTAssertTrue(element(app, "compose.helpMeWrite.undo").appears(timeout: 5),
                      "with a version, the bar shows Undo")
        XCTAssertTrue(element(app, "compose.polish").appears(timeout: 5),
                      "a draft of 12+ words offers Polish")
        attachScreenshot(app, "help-me-write-created")

        let refine = element(app, "compose.helpMeWrite.refine")
        XCTAssertTrue(refine.appears(timeout: 5), "with a version, the bar offers Refine")
        refine.click()
        let shorten = app.menuItems["Shorten"]
        XCTAssertTrue(shorten.appears(timeout: 5), "Refine lists Shorten")
        shorten.click()
        XCTAssertTrue(UITestWait.until(10) { self.body(app).contains(self.shortened) },
                      "Shorten replaces the body: \(body(app))")
        XCTAssertFalse(body(app).contains(created), "the long version is gone")
        attachScreenshot(app, "help-me-write-shortened")

        element(app, "compose.helpMeWrite.undo").click()
        XCTAssertTrue(UITestWait.until(5) { self.body(app) == first },
                      "Undo restores the first version: \(body(app))")
        XCTAssertTrue(element(app, "compose.helpMeWrite.redo").isEnabled, "and Redo goes forward again")
        attachScreenshot(app, "help-me-write-undone")
    }

    /// A reply of 12+ words: Polish sits on the quote pill's row, not on a
    /// row of its own (more room for the body).
    func testPolishSharesTheQuotePillRow() {
        let app = launchDemo()
        let thread = element(app, "threadRow.you@example.com:t1")
        XCTAssertTrue(thread.appears(timeout: 10))
        thread.click()
        XCTAssertTrue(element(app, "threadSubject").appears(timeout: 5), "the conversation is open")
        app.typeKey("r", modifierFlags: [])
        let card = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN {'composeCard', 'composeInline'}")).firstMatch
        XCTAssertTrue(card.appears(timeout: 5), "a reply opens the compose view")
        let editor = element(app, "compose.body")
        XCTAssertTrue(editor.appears(timeout: 5))
        editor.click()
        app.typeText("Thanks Ada, the new timeline works for us and the budget follows by Friday")
        let pill = card.buttons.matching(NSPredicate(format: "label == 'Show quoted text'")).firstMatch
        XCTAssertTrue(pill.appears(timeout: 5), "the quote is behind the pill")
        let polish = element(app, "compose.polish")
        XCTAssertTrue(polish.appears(timeout: 5), "a reply of 12+ words offers Polish")
        XCTAssertLessThan(abs(pill.frame.midY - polish.frame.midY), 4,
                          "Polish on the pill's row: pill \(pill.frame), Polish \(polish.frame)")
        attachScreenshot(app, "reply-polish-by-pill")
    }
}
