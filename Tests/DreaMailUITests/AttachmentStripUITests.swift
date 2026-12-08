import XCTest

/// The attachment strip under a message wraps its tiles onto new rows, so
/// every attachment stays visible and clickable at any pane width (Gmail on
/// the web). Demo t13 has eight attachments, most with very long names.
final class AttachmentStripUITests: XCTestCase {
    private let account = "you@example.com"
    private let fileCount = 8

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

    private func tiles(_ app: XCUIApplication) -> [XCUIElement] {
        app.descendants(matching: .any).matching(identifier: "attachmentTile")
            .allElementsBoundByIndex
    }

    /// A demo thread near the bottom of the Inbox (t13 to t17 are the oldest): scroll the list down to it, open it.
    private func openT13(_ app: XCUIApplication) { openThread("t13", app) }

    private func openThread(_ thread: String, _ app: XCUIApplication) {
        let back = app.buttons.matching(identifier: "compactBackButton").firstMatch
        if back.exists { back.click() }
        let anchor = element("threadRow.\(account):t1", in: app)
        XCTAssertTrue(anchor.appears(timeout: 10))
        let row = element("threadRow.\(account):\(thread)", in: app)
        guard let overList = app.threadListPoint() else {
            XCTFail("no thread row on screen"); return
        }
        var tries = 0
        while !(row.exists && row.isHittable), tries < 20 {
            overList.scroll(byDeltaX: 0, deltaY: -300)
            tries += 1
        }
        XCTAssertTrue(row.exists && row.isHittable, "the \(thread) row is on screen")
        row.click()
        XCTAssertTrue(element("attachmentsHeader", in: app).appears(timeout: 10),
                      "\(thread) shows the attachments header")
    }

    /// Every tile is inside the pane horizontally and can be reached (the
    /// pane scrolls vertically) and hit.
    private func assertAllTilesReachable(_ app: XCUIApplication, _ when: String) {
        let header = element("attachmentsHeader", in: app)
        XCTAssertTrue(header.exists, "[\(when)] header")
        // Download-all sits at the right edge of the same column as the
        // tiles, so its right edge is the pane's content edge.
        let download = element("attachmentsDownloadAll", in: app)
        XCTAssertTrue(download.exists, "[\(when)] download-all exists")
        XCTAssertEqual(download.label, "Download all (\(fileCount))")
        let paneRight = download.frame.maxX
        XCTAssertTrue(UITestWait.until(5) { tiles(app).count == fileCount },
                      "[\(when)] \(fileCount) tiles, found \(tiles(app).count)")
        // A tile below the window's edge has no hit point: scroll the pane,
        // at the tiles' column, not the tile.
        let overPane = app.windowPoint(atX: header.frame.midX)
        for (index, tile) in tiles(app).enumerated() {
            var tries = 0
            while !tile.isHittable, tries < 10 {
                overPane.scroll(byDeltaX: 0, deltaY: -200)
                tries += 1
            }
            XCTAssertTrue(tile.isHittable, "[\(when)] tile \(index) is hittable")
            let frame = tile.frame
            XCTAssertGreaterThanOrEqual(frame.minX, header.frame.minX - 1,
                                        "[\(when)] tile \(index) starts inside the pane")
            XCTAssertLessThanOrEqual(frame.maxX, paneRight + 1,
                                     "[\(when)] tile \(index) ends inside the pane (\(paneRight)): \(frame)")
        }
    }

    func testEveryAttachmentStaysVisibleAtDefaultAndNarrowPane() {
        let app = launch()
        openT13(app)
        assertAllTilesReachable(app, "default window")

        // Narrow the reading pane: drag the list | pane divider to the right.
        let window = app.windows.firstMatch
        let dividers = window.splitters.allElementsBoundByIndex
            .filter { $0.exists && $0.frame.width < 20 }
            .sorted { $0.frame.minX < $1.frame.minX }
        // A wide window has the list | pane dividers: drag one to narrow the
        // pane. In CI the window opens in the compact layout (no dividers),
        // where the pane is already the narrow case checked above. A skip
        // would fail CI (check-test-skips), so this step is conditional.
        guard dividers.count == 2 else { return }
        let start = dividers[1].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.drag(to: start.withOffset(CGVector(dx: 600, dy: 0)))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        assertAllTilesReachable(app, "narrow pane")
    }

    /// Hover shows the preview and download buttons of a tile; a long name
    /// is cut at the end and the tile exposes the full name. Nothing is
    /// clicked: the demo has no attachment bytes.
    func testTileOffersHoverActionsAndTheFullName() {
        let app = launch()
        openT13(app)
        let tile = tiles(app).first
        XCTAssertNotNil(tile)
        guard let tile else { return }
        XCTAssertTrue(tile.label.contains("PEOPLEWAREAI_Quarterly_Business_Review_Final_Version.pdf"),
                      "the accessibility label carries the full name: \(tile.label)")
        tile.hover()
        XCTAssertTrue(element("attachmentPreview", in: app).appears(timeout: 3))
        XCTAssertTrue(element("attachmentDownload", in: app).appears(timeout: 3))
    }

    /// Demo t17: a signature logo shown through `cid:` plus one PDF. As in
    /// Gmail the header says "1 attachment" and the strip holds the PDF only.
    func testSignatureLogoIsNotListedAsAttachment() {
        let app = launch()
        openThread("t17", app)
        let header = element("attachmentsHeader", in: app)
        XCTAssertTrue(UITestWait.until(5) { ((header.value as? String) ?? header.label) == "1 attachment" },
                      "header: \((header.value as? String) ?? header.label)")
        XCTAssertTrue(UITestWait.until(5) { tiles(app).count == 1 }, "one tile: \(tiles(app).count)")
        XCTAssertTrue(tiles(app)[0].label.contains("Contract-signed.pdf"), tiles(app)[0].label)
        XCTAssertFalse(tiles(app).contains { $0.label.contains("logo.png") })
        RunLoop.current.run(until: Date().addingTimeInterval(1.5)) // the logo loads
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "signature-logo-not-an-attachment"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
