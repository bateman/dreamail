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
        remove.hover()
        remove.click()
        XCTAssertTrue(UITestWait.until { !self.element(app, "labelChip.search.Label_research").exists },
                      "the label's chip is gone")
        XCTAssertFalse(element(app, "searchAllGmail").exists, "the x runs no search")
        XCTAssertTrue(row(app, "t2").appears(timeout: 5), "the conversation stays in the Inbox")
    }

    func testInboxXArchivesWithUndo() {
        let app = launch()
        open(app, "t9")
        let remove = element(app, "labelChip.remove.INBOX")
        XCTAssertTrue(remove.appears(timeout: 10), "the Inbox chip has an x")
        XCTAssertEqual(remove.label, "Remove label Inbox")
        print("LabelChip Inbox x frame \(remove.frame), search \(element(app, "labelChip.search.INBOX").frame)")
        remove.click()
        // Let the archive's row removal and selection advance settle before
        // the next accessibility query.
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(app.buttons["undoToast.undo"].appears(timeout: 5),
                      "the archive offers Undo, as Gmail's")
        XCTAssertTrue(UITestWait.until { !self.row(app, "t9").exists },
                      "the conversation leaves the Inbox list")
    }

    // TEMPORARY probe (to be removed): does archiving the open conversation
    // with `e` crash the same way as the Inbox chip's x?
    func testProbeKeyboardArchiveOfOpenConversation() {
        let app = launch()
        open(app, "t9")
        XCTAssertTrue(element(app, "labelChip.search.INBOX").appears(timeout: 10))
        app.typeKey("e", modifierFlags: [])
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(app.buttons["undoToast.undo"].appears(timeout: 5), "e offers Undo")
    }
}
