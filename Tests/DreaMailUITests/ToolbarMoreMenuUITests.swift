import XCTest
import AppKit

/// The conversation toolbar's "More" is Gmail's "⋮" (no chevron), the size of
/// its neighbours, and every item of its menu has an icon. Demo data only.
final class ToolbarMoreMenuUITests: XCTestCase {
    private func launch() -> XCUIApplication {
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

    private func keep(_ name: String, _ element: XCUIElement) {
        let attachment = XCTAttachment(screenshot: element.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func inkRuns(_ item: XCUIElement) -> [ClosedRange<CGFloat>] {
        guard let cg = item.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              cg.width > 0 else { return [] }
        return MenuInk.runs(cg, scale: CGFloat(cg.width) / max(item.frame.width, 1))
    }

    /// The pop-up read from the screen, below `more`: the rows' marks, when
    /// they all pass `MenuInk.problems`. The AX tree sometimes does not list
    /// an open pop-up (main, run 47684163335: the screenshots showed the menu
    /// open with an icon on every row; every poll of the menu items missed,
    /// over three click/Escape cycles, with a fresh app proxy too).
    private func menuFromScreen(below more: CGRect) -> (rows: Int, problems: [String]) {
        let scale = NSScreen.main?.backingScaleFactor ?? 1
        guard let shot = XCUIScreen.main.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              // Right-aligned with the button, from just under its middle. The
              // crop starts 10 pt left of where the icons do (the menu is ~190
              // pt wide): from 175 the icons sat at x = 3, and `MenuInk.problems`
              // drops marks under 4 pt as the border, so a 1 pt shift in the
              // button's frame made the icon vanish and the title read as a
              // glyph (run 48255932409).
              let crop = shot.cropping(to: CGRect(x: (more.maxX - 185) * scale, y: (more.midY + 10) * scale,
                                                  width: 181 * scale, height: 290 * scale)) else {
            return (0, ["no screenshot"])
        }
        let rows = MenuInk.rows(crop, scale: scale)
        return (rows.count, MenuInk.problems(rows.enumerated().map { ("row \($0.offset + 1)", $0.element) },
                                             minRows: 6))
    }

    func testMoreIsAVerticalEllipsisAsBigAsItsNeighboursAndItsMenuHasIcons() {
        let app = launch()
        let back = app.buttons.matching(identifier: "compactBackButton").firstMatch
        if back.exists { back.click() }
        let threadRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'threadRow.'")).firstMatch
        XCTAssertTrue(threadRow.appears(timeout: 10))
        threadRow.click()
        // More is a toolbar button as its neighbours (it opens an NSMenu).
        let more = app.toolbars.buttons["More"]
        XCTAssertTrue(more.appears(timeout: 10), "the toolbar's More button")
        let found = "More is a \(more.elementType.rawValue) \(more.frame)"
        // Height: as every button of the group. Width: the group's buttons
        // differ by themselves (Label 38, Delete 36 pt) and the last one takes
        // the group's trailing margin, so More may be as wide as the widest,
        // and as narrow as the narrowest, give or take 4 pt.
        let group = app.toolbars.buttons.allElementsBoundByIndex.filter {
            $0.identifier != "toolbar.more" && $0.label != "More" && !$0.frame.isEmpty
                && abs($0.frame.midY - more.frame.midY) <= 2
                && abs($0.frame.height - more.frame.height) <= 8
                && $0.frame.minX > app.windows.firstMatch.frame.midX
        }
        XCTAssertGreaterThanOrEqual(group.count, 3, "the group's buttons; \(found)")
        for button in group {
            XCTAssertEqual(more.frame.height, button.frame.height, accuracy: 1,
                           "height as \(button.label) \(button.frame); \(found)")
        }
        let widths = group.map(\.frame.width)
        if let narrow = widths.min(), let wide = widths.max() {
            XCTAssertGreaterThanOrEqual(more.frame.width, narrow - 4, "width, \(widths); \(found)")
            XCTAssertLessThanOrEqual(more.frame.width, wide + 4, "width, \(widths); \(found)")
        }
        keep("More button", more)
        let names = ["Copy as Markdown", "Save as Markdown…", "Copy Gmail link", "Snooze",
                     "Move to…", "Open in Gmail"]
        // The pop-up is an app menu (an `NSHostingMenu`), and the menu bar has
        // items of the same names (Snooze, Move to…). A closed menu's items
        // have an empty frame (run 47507985966: "Move to…" read as
        // `menuAction:` with an empty frame), so take the one on screen.
        // run 47618163920: the menu was open on screen, yet this app proxy never
        // listed its items (its AX element for the pop-up was stale, "Failed to
        // lookup parent ... kAXErrorInvalidUIElement"); so a miss swaps the
        // proxy for a fresh one, which asks the app for its menus again.
        var menuApp = app
        func menuRow(_ name: String) -> XCUIElement {
            let all = menuApp.menuItems.matching(NSPredicate(
                format: "label == %@ OR title == %@", name, name))
            return all.allElementsBoundByIndex.first { !$0.frame.isEmpty } ?? all.firstMatch
        }
        var opened = false
        var screenMenu = (rows: 0, problems: [String]())
        // Click again until it shows, as SignatureMenuUITests does for the
        // compose menu opened the same way: a first click can be lost while
        // the window is still taking the focus.
        let deadline = Date().addingTimeInterval(20)
        repeat {
            more.click()
            // Long enough for a pop-up that is slow to show; a second click
            // while it is open would only land on the menu.
            opened = UITestWait.until(5) {
                let r = menuRow("Copy as Markdown")
                return r.exists && !r.frame.isEmpty
            }
            if !opened {
                // What the screen shows when the click did not open the menu
                // (a CI failure left no picture of it).
                let miss = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                miss.name = "More menu missing"
                miss.lifetime = .keepAlways
                add(miss)
                menuApp = XCUIApplication(bundleIdentifier: "io.github.bateman.DreaMail.uitest")
                opened = UITestWait.until(2) {
                    let r = menuRow("Copy as Markdown")
                    return r.exists && !r.frame.isEmpty
                }
                if !opened {
                    // The AX tree may still miss a menu that is open.
                    screenMenu = menuFromScreen(below: more.frame)
                    if screenMenu.problems.isEmpty { break }
                    menuApp.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
                    Thread.sleep(forTimeInterval: 1)
                }
            }
        } while !opened && Date() < deadline
        let viaScreen = !opened && screenMenu.problems.isEmpty && screenMenu.rows > 0
        if viaScreen {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "More menu (read from the screen)"
            shot.lifetime = .keepAlways
            add(shot)
            app.typeKey(.escape, modifierFlags: [])
            return
        }
        XCTAssertTrue(opened, "the menu opened; from the screen: \(screenMenu); menus: " + app.menus.allElementsBoundByIndex
            .map { "\($0.elementType.rawValue) \($0.frame) \($0.menuItems.count) items" }
            .joined(separator: "; ") + "; \(found)")
        guard opened else { return }
        // The pop-up is outside the window: keep the screen.
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "More menu"
        shot.lifetime = .keepAlways
        add(shot)
        // An icon on every row: the first mark is a glyph (not a word) and
        // every title starts in one column after it. Several words in a title
        // are several marks too, so the count alone proves nothing: without
        // icons the titles start at the item's edge, each after its own words.
        var measured: [(label: String, runs: [ClosedRange<CGFloat>])] = []
        for name in names {
            let item = menuRow(name)
            XCTAssertTrue(item.exists && !item.frame.isEmpty, "\(name) is in the menu")
            measured.append((name, inkRuns(item)))
        }
        let problems = MenuInk.problems(measured, minRows: names.count)
        XCTAssertEqual(problems, [], "an icon on every row, titles in one column")
        app.typeKey(.escape, modifierFlags: [])
    }
}
