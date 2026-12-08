import XCTest

/// Thread rows follow the list's width, as Gmail's do. A wide list keeps one
/// line: checkbox, star, unread dot, sender, subject and snippet, labels,
/// paperclip, date. A narrow one (the column beside the reading pane) wraps
/// onto three: sender and date; subject; snippet and labels, with the star
/// in the right column, centred on lines 2 and 3. In both, hovering puts the
/// four actions where the paperclip and the date were.
final class ThreadRowWrappingUITests: XCTestCase {
    /// `narrow`: three panes (threshold lowered for the 1024 pt CI screen),
    /// so the list is the 420–560 pt middle column. Otherwise the reading
    /// pane is hidden and the list fills the window.
    private func launch(narrow: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        // The short label list: a ~70-row sidebar makes every query slow.
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        // Exposes the row's buttons and texts to the accessibility tree.
        app.launchEnvironment["DREAMAIL_UI_ROW_BUTTONS"] = "1"
        if narrow { app.launchEnvironment["DREAMAIL_THREE_PANE_MIN_WIDTH"] = "900" }
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane",
                                "-readingPaneHidden", narrow ? "NO" : "YES",
                                "-groupBy", "date",
                                "-fontScale", "1",
                                "-listDensity", "comfortable"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        // The pointer off the rows: one left over a row by an earlier test
        // hovers it at launch, and a hovered row hides its date.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            .withOffset(CGVector(dx: 0, dy: 4)).hover()
        return app
    }

    private func row(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(identifier: "threadRow.you@example.com:\(id)").firstMatch
    }

    private func part(_ row: XCUIElement, _ id: String) -> XCUIElement {
        row.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func action(_ row: XCUIElement, _ id: String) -> XCUIElement {
        row.descendants(matching: .button).matching(identifier: "rowAction.\(id)").firstMatch
    }

    /// Frames of `ids` in `row`, each once on screen.
    private func frames(_ row: XCUIElement, _ ids: [String],
                        file: StaticString = #filePath, line: UInt = #line) -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        for id in ids {
            let element = part(row, id)
            XCTAssertTrue(element.appears(timeout: 5), "\(id) shows in the row", file: file, line: line)
            out[id] = element.frame
        }
        return out
    }

    /// Distinct text lines among `frames`: mid-points less than half a
    /// line apart share one.
    private func lineCount(_ frames: [CGRect]) -> Int {
        var lines: [CGFloat] = []
        for midY in frames.map(\.midY).sorted() where lines.last.map({ midY - $0 > 8 }) ?? true {
            lines.append(midY)
        }
        return lines.count
    }

    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Hovering hides the date and the paperclip and shows the four actions,
    /// in order, on the date's line and ending where the date ended; the
    /// row's texts (`unmoved`) keep their place and height. Not the row's
    /// own frame: its accessibility frame takes in the hover buttons' hit
    /// area while nothing on screen moves.
    private func assertHoverActionsReplaceTheDate(_ app: XCUIApplication, _ row: XCUIElement,
                                                  unmoved: [String], shot: String,
                                                  file: StaticString = #filePath, line: UInt = #line) {
        let date = part(row, "rowDate")
        XCTAssertTrue(date.appears(timeout: 5), file: file, line: line)
        let dateFrame = date.frame
        XCTAssertFalse(action(row, "archive").exists, "no actions before hovering", file: file, line: line)
        let before = frames(row, unmoved, file: file, line: line)

        row.hover()
        let ids = ["archive", "trash", "toggleRead", "snooze"]
        let buttons = ids.map { action(row, $0) }
        for (id, b) in zip(ids, buttons) {
            XCTAssertTrue(b.appears(timeout: 5), "\(id) shows on hover", file: file, line: line)
        }
        XCTAssertTrue(date.waitForNonExistence(timeout: 5), "the date makes way", file: file, line: line)
        XCTAssertTrue(part(row, "rowAttachment").waitForNonExistence(timeout: 5),
                      "the paperclip makes way", file: file, line: line)
        let xs = buttons.map(\.frame.minX)
        XCTAssertEqual(xs, xs.sorted(), "archive, delete, mark unread, snooze", file: file, line: line)
        for b in buttons {
            XCTAssertEqual(b.frame.midY, dateFrame.midY, accuracy: 4,
                           "\(b.identifier) on the date's line", file: file, line: line)
        }
        XCTAssertEqual(buttons.last!.frame.maxX, dateFrame.maxX, accuracy: 6,
                       "the actions end where the date ended", file: file, line: line)
        let during = frames(row, unmoved, file: file, line: line)
        for id in unmoved {
            XCTAssertEqual(during[id]!.minY, before[id]!.minY, accuracy: 0.5,
                           "hover does not move \(id)", file: file, line: line)
            XCTAssertEqual(during[id]!.height, before[id]!.height, accuracy: 0.5,
                           "hover does not resize \(id)", file: file, line: line)
        }
        screenshot(app, shot)
    }

    func testWideListKeepsOneLine() {
        let app = launch(narrow: false)
        let labelled = row(app, "t2")   // three messages, Research label
        let clipped = row(app, "t4")    // attachment
        XCTAssertTrue(labelled.appears(timeout: 10), "demo inbox should load")
        XCTAssertTrue(clipped.appears(timeout: 5))
        let list = app.windows.firstMatch.frame.width
        print("ThreadRowWrapping: wide row \(labelled.frame.width) pt in a \(list) pt window")

        XCTContext.runActivity(named: "One line, in Gmail's order") { _ in
            let f = frames(labelled, ["rowStar", "rowSender", "rowSubject", "rowLabelChip", "rowDate"])
            XCTAssertEqual(lineCount(Array(f.values)), 1, "one line: \(f)")
            let order = ["rowStar", "rowSender", "rowSubject", "rowLabelChip", "rowDate"].map { f[$0]!.minX }
            XCTAssertEqual(order, order.sorted(), "star, sender, subject, label, date: \(f)")
            let c = frames(clipped, ["rowSender", "rowSubject", "rowAttachment", "rowDate"])
            XCTAssertEqual(lineCount(Array(c.values)), 1, "one line: \(c)")
            XCTAssertLessThan(c["rowAttachment"]!.maxX, c["rowDate"]!.maxX, "paperclip before the date")
            XCTAssertLessThan(c["rowSubject"]!.minX, c["rowAttachment"]!.minX)
            screenshot(app, "Wide list")
        }
        XCTContext.runActivity(named: "Hover: actions take the date's place") { _ in
            assertHoverActionsReplaceTheDate(app, clipped, unmoved: ["rowSender", "rowSubject"],
                                             shot: "Wide list: hover")
        }
    }

    func testNarrowListWrapsOntoThreeLines() {
        let app = launch(narrow: true)
        let labelled = row(app, "t2")
        let clipped = row(app, "t4")
        XCTAssertTrue(labelled.appears(timeout: 10), "demo inbox should load")
        XCTAssertTrue(clipped.appears(timeout: 5))
        print("ThreadRowWrapping: narrow row \(labelled.frame.width) pt")
        XCTAssertLessThan(labelled.frame.width, 607.5, "the list column is below the threshold")

        XCTContext.runActivity(named: "Three lines: sender and date; subject; snippet and labels") { _ in
            let ids = ["rowSender", "rowDate", "rowSubject", "rowSnippet", "rowLabelChip", "rowStar"]
            let f = frames(labelled, ids)
            let sender = f["rowSender"]!, date = f["rowDate"]!, subject = f["rowSubject"]!
            let snippet = f["rowSnippet"]!, chip = f["rowLabelChip"]!, star = f["rowStar"]!
            XCTAssertEqual(lineCount([sender, date, subject, snippet, chip]), 3, "three lines: \(f)")
            // Line 1: sender left, date right.
            XCTAssertEqual(sender.midY, date.midY, accuracy: 4, "sender and date share line 1")
            XCTAssertLessThan(sender.maxX, date.minX)
            XCTAssertGreaterThan(date.maxX, labelled.frame.midX, "date on the right")
            // Line 2: the subject alone, below line 1.
            XCTAssertGreaterThan(subject.midY, sender.maxY, "subject below the sender")
            XCTAssertEqual(subject.minX, sender.minX, accuracy: 4, "subject under the sender")
            // Line 3: snippet, then the labels on the right.
            XCTAssertGreaterThan(snippet.midY, subject.maxY, "snippet below the subject")
            XCTAssertEqual(chip.midY, snippet.midY, accuracy: 4, "labels on the snippet's line")
            XCTAssertGreaterThan(chip.minX, snippet.minX, "labels after the snippet")
            XCTAssertGreaterThanOrEqual(chip.width, 20, "the label is not squeezed out by the snippet: \(chip)")
            // The star: right column, centred on lines 2 and 3.
            XCTAssertGreaterThan(star.minX, chip.maxX - 0.5, "star right of the labels")
            XCTAssertGreaterThan(star.minX, subject.minX, "star right of the subject")
            XCTAssertEqual(star.midY, (subject.midY + snippet.midY) / 2, accuracy: 3,
                           "star centred on lines 2 and 3: \(f)")
            // Line 1 of the attachment row: paperclip next to the date.
            let c = frames(clipped, ["rowSender", "rowAttachment", "rowDate"])
            XCTAssertEqual(c["rowAttachment"]!.midY, c["rowDate"]!.midY, accuracy: 4)
            XCTAssertLessThan(c["rowAttachment"]!.maxX, c["rowDate"]!.maxX, "paperclip before the date")
            XCTAssertLessThan(c["rowSender"]!.maxX, c["rowAttachment"]!.minX)
            screenshot(app, "Narrow list")
        }
        XCTContext.runActivity(named: "Hover: actions take the date's place on line 1") { _ in
            assertHoverActionsReplaceTheDate(app, clipped, unmoved: ["rowSender", "rowSubject", "rowSnippet"],
                                             shot: "Narrow list: hover")
        }
    }
}
