import XCTest

/// The label chips in the reading pane's header, as in Gmail web: the
/// name searches for the label (`label:investment-updates` for "Investment
/// Updates"), the x removes it; system chips search by their own operator
/// (`in:inbox`). Each zone is its own accessibility element. Demo inbox:
/// t9 carries "Investment Updates", t2 "Research".
final class ReadingPaneLabelChipUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-readingPaneHidden", "NO"]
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

    /// True once the element's frame is the same on three polls in a row.
    private func waitStill(_ e: XCUIElement) -> Bool {
        var last = e.frame
        var same = 0
        return UITestWait.until {
            let now = e.frame
            same = now == last ? same + 1 : 0
            last = now
            return same >= 3
        }
    }

    private func row(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        element(app, "threadRow.you@example.com:\(id)")
    }

    private func rowIds(_ app: XCUIApplication) -> Set<String> {
        Set(app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'threadRow.'"))
            .allElementsBoundByIndex.filter(\.exists).map(\.identifier))
    }

    private func searchFieldValue(_ app: XCUIApplication) -> String {
        let field = app.textFields.matching(NSPredicate(format: "placeholderValue == 'Search'")).firstMatch
        return field.value as? String ?? ""
    }

    private func open(_ app: XCUIApplication, _ id: String) {
        let r = row(app, id)
        XCTAssertTrue(r.appears(timeout: 10), "row \(id) is listed")
        r.click()
    }

    func testNameSearchesForTheLabelAndSystemChipsUseTheirOperator() {
        let app = launch()
        open(app, "t9")
        let search = element(app, "labelChip.search.Label_investment")
        let remove = element(app, "labelChip.remove.Label_investment")
        XCTAssertTrue(search.appears(timeout: 10), "the chip's name is a button")
        XCTAssertTrue(remove.exists, "the chip's x is a button of its own")
        XCTAssertEqual(search.label, "Search label Investment Updates")
        XCTAssertEqual(remove.label, "Remove label Investment Updates")
        XCTAssertNotEqual(search.frame, remove.frame)
        XCTAssertLessThan(search.frame.midX, remove.frame.midX, "the name is left of the x")

        search.click()
        XCTAssertTrue(UITestWait.until { self.searchFieldValue(app) == "label:investment-updates" },
                      "the search field holds the label query (\(searchFieldValue(app)))")
        XCTAssertTrue(UITestWait.until { self.rowIds(app) == ["threadRow.you@example.com:t9"] },
                      "only the label's conversations are listed (\(rowIds(app)))")
        XCTAssertTrue(element(app, "searchAllGmail").appears(timeout: 5), "the search results bar is shown")

        open(app, "t9")
        let inbox = element(app, "labelChip.search.INBOX")
        XCTAssertTrue(inbox.appears(timeout: 10), "the Inbox chip is shown")
        XCTAssertEqual(inbox.label, "Search label Inbox")
        inbox.click()
        XCTAssertTrue(UITestWait.until { self.searchFieldValue(app) == "in:inbox" },
                      "the Inbox chip searches in:inbox (\(searchFieldValue(app)))")
        XCTAssertTrue(row(app, "t3").appears(timeout: 10), "Inbox conversations are listed")
    }

    func testXRemovesTheLabel() {
        let app = launch()
        open(app, "t2")
        let remove = element(app, "labelChip.remove.Label_research")
        XCTAssertTrue(remove.appears(timeout: 10))
        // The pane scrolls to the newest message once its body is laid out;
        // a click placed before that lands where the x no longer is.
        XCTAssertTrue(element(app, "messageBody").appears(timeout: 10))
        XCTAssertTrue(waitStill(remove), "the chip's x stopped moving: \(remove.frame)")
        // The pane opens on the newest message: in a pane narrower than CI's
        // the chips above it are scrolled out of view. Scroll back to them.
        let overPane = app.readingPanePoint()
        for _ in 0..<10 where !remove.isHittable {
            overPane.scroll(byDeltaX: 0, deltaY: 300)
        }
        XCTAssertTrue(remove.isHittable, "the chip's x is on screen: \(remove.frame)")
        XCTAssertTrue(waitStill(remove), "the chip's x stopped moving: \(remove.frame)")
        remove.hover()
        remove.click()
        XCTAssertTrue(UITestWait.until { !self.element(app, "labelChip.search.Label_research").exists },
                      "the label's chip is gone")
        XCTAssertFalse(element(app, "searchAllGmail").exists, "the x runs no search")
        let undo = element(app, "undoToast.undo")
        XCTAssertTrue(undo.appears(timeout: 5), "the removal offers Undo, as Gmail's")
        XCTAssertTrue(app.staticTexts["Conversation removed from \"Research\""].exists,
                      "the toast names the label")
        // At the CI window width the open conversation covers the list: its
        // Inbox chip shows it stays open and in the Inbox.
        XCTAssertTrue(element(app, "labelChip.search.INBOX").exists,
                      "the conversation stays open, in the Inbox")
        undo.click()
        XCTAssertTrue(element(app, "labelChip.search.Label_research").appears(timeout: 5),
                      "Undo puts the label back")
    }

    func testInboxXArchivesWithUndo() {
        let app = launch()
        open(app, "t9")
        let remove = element(app, "labelChip.remove.INBOX")
        XCTAssertTrue(remove.appears(timeout: 10), "the Inbox chip has an x")
        XCTAssertEqual(remove.label, "Remove label Inbox")
        remove.click()
        XCTAssertTrue(app.buttons["undoToast.undo"].appears(timeout: 5),
                      "the archive offers Undo, as Gmail's")
    }
}
