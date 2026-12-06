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

    /// Each run of ink across `item`, in points from its left edge. A
    /// column has ink when its middle rows are not one flat colour (a
    /// glyph or a letter; a highlight or a plain background is flat);
    /// marks closer than `gap` are one run, as the letters of a word.
    private func inkRuns(_ item: XCUIElement, gap: CGFloat = 2.5) -> [ClosedRange<CGFloat>] {
        guard let cg = item.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              cg.width > 0, cg.height > 3 else { return [] }
        let w = cg.width, h = cg.height
        let scale = CGFloat(w) / max(item.frame.width, 1)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return [] }
        let rows = (h / 4)..<(h - h / 4)
        let inked: [Bool] = (0..<w).map { x in
            var low = 255, high = 0
            for y in rows {
                let i = (y * w + x) * 4
                let luminance = (Int(pixels[i]) * 3 + Int(pixels[i + 1]) * 6 + Int(pixels[i + 2])) / 10
                low = min(low, luminance)
                high = max(high, luminance)
            }
            return high - low > 70
        }
        let maxGap = max(Int(gap * scale), 1)
        var runs: [ClosedRange<CGFloat>] = []
        var x = 0
        while x < w {
            guard inked[x] else { x += 1; continue }
            var end = x
            var probe = x + 1
            while probe < w, probe - end <= maxGap {
                if inked[probe] { end = probe }
                probe += 1
            }
            runs.append(CGFloat(x) / scale...CGFloat(end + 1) / scale)
            x = probe
        }
        // A mark on the item's left edge is the menu's border, not a glyph:
        // the first item's frame takes in the menu's rounded top corner, and
        // on some runners that edge was inked at x = 0, so "Open" read as
        // that edge, then its icon as the title (main, run 47454361930:
        // marks at 0, 17, 36; the other items at 17, 36).
        return runs.filter { $0.lowerBound >= 2 }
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
                    menuApp.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
                    Thread.sleep(forTimeInterval: 1)
                }
            }
        } while !opened && Date() < deadline
        XCTAssertTrue(opened, "the menu opened; menus: " + app.menus.allElementsBoundByIndex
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
        var titleStarts: [String: CGFloat] = [:]
        for name in names {
            let item = menuRow(name)
            XCTAssertTrue(item.exists && !item.frame.isEmpty, "\(name) is in the menu")
            let runs = inkRuns(item).filter { $0.lowerBound >= 4 }
            XCTAssertGreaterThanOrEqual(runs.count, 2, "\(name): an icon, then the title; marks at \(runs)")
            guard runs.count >= 2 else { continue }
            XCTAssertLessThanOrEqual(runs[0].upperBound - runs[0].lowerBound, 24,
                                     "\(name): the first mark is a glyph; marks at \(runs)")
            titleStarts[name] = runs[1].lowerBound
        }
        if let low = titleStarts.values.min(), let high = titleStarts.values.max() {
            XCTAssertLessThanOrEqual(high - low, 2, "every title starts after the icon column: \(titleStarts)")
        }
        XCTAssertEqual(titleStarts.count, names.count, "every row measured")
        app.typeKey(.escape, modifierFlags: [])
    }
}
