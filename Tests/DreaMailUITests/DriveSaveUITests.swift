import XCTest

/// "Add to Drive" and Organize on a received attachment, as Gmail on the
/// web (DEC-209), against the demo's fake Drive (no network). Demo t17 has
/// one PDF.
final class DriveSaveUITests: XCTestCase {
    private let account = "you@example.com"

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchEnvironment["DREAMAIL_UI_TEST_WINDOW_WIDTH"] = "1024"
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

    private func openT17(_ app: XCUIApplication) {
        let back = app.buttons.matching(identifier: "compactBackButton").firstMatch
        if back.exists { back.click() }
        XCTAssertTrue(element("threadRow.\(account):t1", in: app).appears(timeout: 10))
        let row = element("threadRow.\(account):t17", in: app)
        guard let overList = app.threadListPoint() else { XCTFail("no thread row on screen"); return }
        var tries = 0
        while !(row.exists && row.isHittable), tries < 20 {
            overList.scroll(byDeltaX: 0, deltaY: -300)
            tries += 1
        }
        row.click()
        XCTAssertTrue(element("attachmentsHeader", in: app).appears(timeout: 10))
    }

    /// Hovers the tile once the reading pane is scrolled to its end: a hover
    /// button below the visible area makes XCUITest scroll before the click,
    /// the pointer leaves the tile and the button goes (CI, December 2026).
    private func hoverTile(_ tile: XCUIElement, in app: XCUIApplication) {
        app.readingPanePoint().scroll(byDeltaX: 0, deltaY: -2000)
        XCTAssertTrue(tile.staysInPlace(), "the tile is in place")
        tile.hover()
    }

    func testSaveThenOrganizeMovesTheFile() {
        let app = launch()
        openT17(app)
        XCTAssertTrue(element("attachmentsAddToDrive", in: app).exists, "header offers Add to Drive")

        let tile = element("attachmentTile", in: app)
        hoverTile(tile, in: app)
        let add = element("attachmentAddToDrive", in: app)
        XCTAssertTrue(add.appears(timeout: 3))
        add.click()

        // Saved: the popover, the grey header, and a folder on the tile.
        XCTAssertTrue(element("driveAddedPopover", in: app).appears(timeout: 5), "Added to My Drive popover")
        XCTAssertTrue(element("attachmentsAddedToDrive", in: app).exists, "header reads Added to Drive")
        XCTAssertFalse(element("attachmentsAddToDrive", in: app).exists)
        XCTAssertTrue(element("attachmentDriveOrganize", in: app).exists, "the tile's Drive button is a folder")

        element("driveOrganize", in: app).click()
        let move = element("driveMoveConfirm", in: app)
        XCTAssertTrue(move.appears(timeout: 5), "the Move sheet opens")
        XCTAssertFalse(move.isEnabled, "Move waits for a folder")
        XCTAssertTrue(UITestWait.until(5) {
            (self.element("driveCurrentLocation", in: app).label).contains("My Drive")
        }, "current location: \(element("driveCurrentLocation", in: app).label)")

        element("driveMoveTab.All locations", in: app).click()
        let myDrive = element("driveMoveOpen.My Drive", in: app)
        XCTAssertTrue(myDrive.appears(timeout: 5))
        myDrive.click()
        let projects = element("driveMoveFolder.Projects", in: app)
        XCTAssertTrue(projects.appears(timeout: 5))
        projects.click()
        let path = element("driveMovePath", in: app)
        XCTAssertTrue(UITestWait.until(5) {
            ((path.value as? String) ?? path.label).contains("My Drive › Projects")
        }, "footer path: \((path.value as? String) ?? path.label)")
        XCTAssertTrue(move.isEnabled)
        move.click()
        XCTAssertTrue(UITestWait.until(5) { !move.exists }, "the sheet closes after Move")

        // The folder button opens the Move sheet directly, now in Projects.
        hoverTile(tile, in: app)
        let organize = element("attachmentDriveOrganize", in: app)
        XCTAssertTrue(organize.appears(timeout: 3))
        organize.click()
        XCTAssertTrue(element("driveMoveConfirm", in: app).appears(timeout: 5))
        XCTAssertTrue(UITestWait.until(5) {
            self.element("driveCurrentLocation", in: app).label.contains("Projects")
        }, "current location: \(element("driveCurrentLocation", in: app).label)")
    }
}
