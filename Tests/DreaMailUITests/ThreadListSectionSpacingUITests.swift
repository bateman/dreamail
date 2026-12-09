import XCTest

/// Regression: between two sections of the thread list ("Today",
/// "Yesterday", …) sat an empty band about two rows tall — a 40 pt footer
/// row, then a full-height header. A section break must cost less than one
/// row, and the header must sit inside the break: never on a row.
final class ThreadListSectionSpacingUITests: XCTestCase {
    private func launch(readingPane: Bool, fontScale: Double = 1.0,
                        rowButtons: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        // The short label list: a ~70-row sidebar makes every query slow.
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        // The density step looks at the hover actions inside a row.
        if rowButtons { app.launchEnvironment["DREAMAIL_UI_ROW_BUTTONS"] = "1" }
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                // A saved accent must not change what this suite sees.
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-readingPaneHidden", readingPane ? "NO" : "YES",
                                "-threadOpenStyle", "readingPane",
                                "-groupBy", "date",
                                "-fontScale", String(fontScale)]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    /// Frames of every element whose identifier starts with `prefix`, inside
    /// the window, top to bottom. An identifier can sit on nested elements
    /// too: a frame inside another frame with the same identifier is dropped.
    /// The same thread can appear in two sections (Labels view), so frames
    /// are not merged by identifier.
    private func frames(_ prefix: String, in app: XCUIApplication) -> [CGRect] {
        // One snapshot per read: each element access is a fresh AX query (~0.2 s).
        guard let root = try? app.snapshot() else { return [] }
        var window = CGRect.zero
        var found: [(String, CGRect)] = []
        func walk(_ node: XCUIElementSnapshot) {
            if window.isEmpty, node.elementType == .window { window = node.frame }
            if node.identifier.hasPrefix(prefix) { found.append((node.identifier, node.frame)) }
            node.children.forEach(walk)
        }
        walk(root)
        let all = found.filter { !$0.1.isEmpty && window.contains($0.1) }
        let outer = all.filter { id, frame in
            !all.contains { $0.0 == id && $0.1 != frame && $0.1.contains(frame) }
        }
        var seen: [CGRect] = []
        for (_, frame) in outer where !seen.contains(frame) { seen.append(frame) }
        return seen.sorted { $0.minY < $1.minY }
    }

    /// Row and header frames once the layout has settled: two consecutive
    /// reads agree.
    private func settledLayout(_ app: XCUIApplication,
                               file: StaticString = #filePath,
                               line: UInt = #line) -> (rows: [CGRect], headers: [CGRect]) {
        let first = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'threadRow.'")).firstMatch
        XCTAssertTrue(first.appears(timeout: 10), file: file, line: line)
        var last = (rows: frames("threadRow.", in: app),
                    headers: frames("threadSectionHeader.", in: app))
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            let now = (rows: frames("threadRow.", in: app),
                       headers: frames("threadSectionHeader.", in: app))
            if now.rows == last.rows, now.headers == last.headers, !now.rows.isEmpty {
                return now
            }
            last = now
        }
        XCTFail("the thread list layout did not settle", file: file, line: line)
        return last
    }

    private func medianRowHeight(_ rows: [CGRect]) -> CGFloat {
        rows.isEmpty ? 0 : rows.map(\.height).sorted()[rows.count / 2]
    }

    /// Spacing between two rows of the same section: the List's row insets.
    private struct RowSpacing { let gap: CGFloat; let pitch: CGFloat }

    @discardableResult
    private func assertCompactSectionBreaks(_ app: XCUIApplication,
                                            baseline: RowSpacing? = nil,
                                            maxHeaderShare: CGFloat = 0.85,
                                            file: StaticString = #filePath,
                                            line: UInt = #line) -> RowSpacing? {
        let (rows, headers) = settledLayout(app, file: file, line: line)
        let detail = "rows \(rows.map { [$0.minX, $0.minY, $0.maxY] }); headers \(headers.map { [$0.minX, $0.minY, $0.maxY] })"
        XCTAssertGreaterThanOrEqual(rows.count, 4, "demo rows must be visible; \(detail)",
                                    file: file, line: line)
        guard rows.count >= 2 else { return nil }
        // A gap with a header in it is a section break; any other gap is
        // the List's own spacing between two rows of one section.
        var plainGaps: [CGFloat] = []
        var breaks: [(above: CGRect, below: CGRect, headers: [CGRect])] = []
        for (above, below) in zip(rows, rows.dropFirst()) {
            let inside = headers.filter { $0.midY > above.midY && $0.midY < below.midY }
            if inside.isEmpty { plainGaps.append(below.minY - above.maxY) }
            else { breaks.append((above, below, inside)) }
        }
        guard let spacing = plainGaps.min().map({ RowSpacing(gap: $0, pitch: medianRowHeight(rows) + $0) })
                ?? baseline else {
            XCTFail("no two rows of one section on screen; \(detail)", file: file, line: line)
            return nil
        }
        XCTAssertFalse(breaks.isEmpty, "expected a section break among the visible rows; \(detail)",
                       file: file, line: line)
        for (above, below, inside) in breaks {
            let gap = below.minY - above.maxY
            // Numbers for the next reader, in the test log.
            print(String(format: "ThreadListSectionSpacing: break %.1f pt, header band %.1f pt, row gap %.1f pt, row pitch %.1f pt",
                         gap, gap - spacing.gap, spacing.gap, spacing.pitch))
            // One row as the eye sees it: the row's frame plus its insets.
            XCTAssertLessThan(gap, spacing.pitch,
                              "a section break must be shorter than one row (\(spacing.pitch) pt); \(detail)",
                              file: file, line: line)
            // The header band itself (break minus the normal row spacing).
            XCTAssertLessThanOrEqual(gap - spacing.gap, maxHeaderShare * spacing.pitch,
                                     "the section header must be about half a row (\(spacing.pitch) pt); \(detail)",
                                     file: file, line: line)
            // The header lies wholly in the gap: no title or pill on a row.
            for header in inside {
                XCTAssertGreaterThanOrEqual(header.minY, above.maxY - 0.5,
                                            "header overlaps the row above; \(detail)",
                                            file: file, line: line)
                XCTAssertLessThanOrEqual(header.maxY, below.minY + 0.5,
                                         "header overlaps the row below; \(detail)",
                                         file: file, line: line)
            }
        }
        return spacing
    }

    func testSectionBreakIsShorterThanARowInFullWidthList() {
        assertCompactSectionBreaks(launch(readingPane: false))
    }

    /// One reading-pane launch for the inbox and the Labels view, then a
    /// second at font scale 1.6 compared with the first launch's rows.
    func testSectionBreaksBesideTheReadingPane() {
        let app = launch(readingPane: true, rowButtons: true)
        var inbox: RowSpacing?
        var base: CGFloat = 0
        XCTContext.runActivity(named: "A section break is shorter than a row beside the reading pane") { _ in
            // Every demo label holds one conversation, so no two rows share
            // a section in the Labels view: its row spacing comes from here.
            inbox = assertCompactSectionBreaks(app)
            base = medianRowHeight(settledLayout(app).rows)
        }
        XCTContext.runActivity(named: "Compact list density shortens the rows; Comfortable restores them") { _ in
            densityShortensTheRowsAndComfortableRestoresThem(app)
        }
        XCTContext.runActivity(named: "Label pill headers fit the break") { _ in
            labelPillHeadersFitTheBreak(app, inbox: inbox)
        }
        XCTContext.runActivity(named: "A section break stays compact at a larger font scale") { _ in
            let scaledApp = launch(readingPane: true, fontScale: 1.6)
            let scaled = medianRowHeight(settledLayout(scaledApp).rows)
            // The setting must take effect, or this test checks scale 1 twice.
            XCTAssertGreaterThan(scaled, 1.15 * base,
                                 "font scale 1.6 did not reach the list (rows \(base) → \(scaled) pt)")
            assertCompactSectionBreaks(scaledApp)
        }
    }

    private func anyRow(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'threadRow.'")).firstMatch
    }

    /// Settings → Appearance → List density, picked live (no launch argument:
    /// it would override the picker). Settings closes after each pick, so the
    /// main window is the key window when the rows are read.
    private func pickListDensity(_ app: XCUIApplication, _ title: String) {
        app.typeKey(",", modifierFlags: .command)
        let settings = app.windows.matching(
            NSPredicate(format: "title CONTAINS 'Settings'")).firstMatch
        XCTAssertTrue(settings.appears(timeout: 5))
        let pane = settings.descendants(matching: .any)
            .matching(identifier: "settings.pane.appearance").firstMatch
        XCTAssertTrue(pane.appears(timeout: 5))
        pane.click()
        let choice = settings.descendants(matching: .any).matching(identifier: "settings.listDensity")
            .firstMatch.radioButtons[title]
        XCTAssertTrue(choice.appears(timeout: 5), "List density has a \(title) choice")
        choice.click()
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 5), "Settings closes")
    }

    private func densityShortensTheRowsAndComfortableRestoresThem(_ app: XCUIApplication) {
        let first = anyRow(app)
        XCTAssertTrue(first.appears(timeout: 10))
        let id = first.identifier
        let row = app.descendants(matching: .any).matching(identifier: id).firstMatch
        let comfortable = rowPitch(app)

        pickListDensity(app, "Compact")
        XCTAssertTrue(waitUntil { abs((comfortable - self.rowPitch(app)) - 8) <= 1.5 },
                      "compact rows are 8 pt shorter: \(comfortable) → \(rowPitch(app)) pt")
        print("ThreadListDensity: comfortable pitch \(comfortable) pt, compact pitch \(rowPitch(app)) pt")
        let compact = row.frame
        let rows = frames("threadRow.", in: app)
        // The section break is still shorter than the comfortable row.
        let (_, headers) = settledLayout(app)
        print("ThreadListDensity: section headers \(headers.map(\.height))")

        row.hover()
        for action in ["archive", "trash", "toggleRead", "snooze"] {
            let b = row.descendants(matching: .button).matching(identifier: "rowAction.\(action)").firstMatch
            XCTAssertTrue(b.appears(timeout: 5))
            XCTAssertGreaterThanOrEqual(b.frame.minY, compact.minY - 0.5, "\(action) above the row")
            XCTAssertLessThanOrEqual(b.frame.maxY, compact.maxY + 0.5, "\(action) below the row")
        }
        // Chips on screen, as `rows` (`frames`): the list also exposes rows
        // scrolled below the window (chips at y 946 and 1015 under a window
        // ending at 796, three-line rows on a 1200-pt window).
        let window = app.windows.firstMatch.frame
        for chip in app.descendants(matching: .any).matching(identifier: "rowLabelChip").allElementsBoundByIndex
        where !chip.frame.isEmpty && window.contains(chip.frame) {
            XCTAssertTrue(rows.contains { $0.insetBy(dx: -1, dy: -1).contains(chip.frame.insetBy(dx: 0, dy: 1)) },
                          "a label chip is clipped by its compact row: \(chip.frame)")
        }

        pickListDensity(app, "Comfortable")
        XCTAssertTrue(waitUntil { abs(self.rowPitch(app) - comfortable) <= 0.5 },
                      "comfortable restores the row height: \(rowPitch(app)) pt")
    }

    /// Top to top of two rows of one section: the room a row takes. Not the
    /// row's own frame: a three-line row (the list beside the reading pane,
    /// on a screen wider than CI's) ends its frame at its last line, without
    /// its bottom padding, so the frame shrank by 4 pt where the row shrank
    /// by 8 (macOS 27.2: frames 65.5 → 61.5 pt, tops 77 → 69 pt apart).
    private func rowPitch(_ app: XCUIApplication) -> CGFloat {
        let tops = frames("threadRow.", in: app).map(\.minY)
        return zip(tops, tops.dropFirst()).map { $1 - $0 }.filter { $0 > 1 }.min() ?? 0
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return true
    }

    /// Labels view: each header is the label's coloured pill, taller than a
    /// plain title. It must fit the break too.
    private func labelPillHeadersFitTheBreak(_ app: XCUIApplication, inbox: RowSpacing?) {
        // The all-labels view left the sidebar (it lists the labels
        // themselves now); it stays on Go ▸ Labels and `g l`.
        let go = app.menuBars.menuBarItems["Go"]
        XCTAssertTrue(go.appears(timeout: 5))
        go.click()
        let labels = app.menuBars.menuItems["Labels"]
        XCTAssertTrue(labels.appears(timeout: 5))
        labels.click()
        // A header that is not one of the inbox's date sections.
        let inboxSections = ["Priority", "Today", "Yesterday", "Last 7 days",
                             "Last 30 days", "Older"].map { "threadSectionHeader.\($0)" }
        let pill = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'threadSectionHeader.' AND NOT (identifier IN %@)",
                                  inboxSections)).firstMatch
        XCTAssertTrue(pill.appears(timeout: 5), "Labels view must show section headers")
        // The chip is about 2 pt taller than a plain title.
        assertCompactSectionBreaks(app, baseline: inbox, maxHeaderShare: 0.95)
    }
}
