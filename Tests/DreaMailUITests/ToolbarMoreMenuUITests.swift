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
        let row = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'threadRow.'")).firstMatch
        XCTAssertTrue(row.appears(timeout: 10))
        row.click()
        let more = app.toolbars.descendants(matching: .any).matching(identifier: "toolbar.more").firstMatch
        XCTAssertTrue(more.appears(timeout: 10), "the toolbar's More")
        // Label and Delete are read as `app.toolbars.buttons[name]`: read More
        // the same way when the toolbar exposes it as a button; otherwise the
        // element with its identifier, and the failure prints what was found
        // (type and frame), since a menu item of a toolbar may expose only
        // the control inside the item (30×28 in run 47499090787).
        let asButton = app.toolbars.buttons["More"]
        let moreItem = asButton.exists ? asButton : more
        let moreFrame = moreItem.frame
        let found = "More is a \(moreItem.elementType.rawValue) \(moreFrame); " +
            app.toolbars.descendants(matching: .any).matching(NSPredicate(
                format: "identifier == 'toolbar.more' OR label == 'More'")).allElementsBoundByIndex
                .map { "\($0.elementType.rawValue) \($0.frame)" }.joined(separator: ", ")
        for name in ["Label", "Delete"] {
            let neighbour = app.toolbars.buttons[name]
            XCTAssertTrue(neighbour.exists, name)
            XCTAssertEqual(moreFrame.width, neighbour.frame.width, accuracy: 1,
                           "width as \(name) \(neighbour.frame); \(found)")
            XCTAssertEqual(moreFrame.height, neighbour.frame.height, accuracy: 1,
                           "height as \(name) \(neighbour.frame); \(found)")
        }
        keep("More button", more)
        more.click()
        let names = ["Copy as Markdown", "Save as Markdown…", "Copy Gmail link", "Snooze",
                     "Move to…", "Open in Gmail"]
        // The menu is the button's own child: the menu bar has items of the
        // same names (Mute, Snooze…), so `app.menuItems[name]` is ambiguous.
        let menu = more.menus.firstMatch
        XCTAssertTrue(menu.appears(timeout: 5), "the menu opened")
        XCTAssertTrue(menu.menuItems["Snooze"].appears(timeout: 5))
        keep("More menu", menu)
        for name in names {
            let item = menu.menuItems[name]
            XCTAssertTrue(item.exists, "\(name) is in the menu")
            // The item's frame inset by 4 pt: the menu's border is not an icon.
            let runs = inkRuns(item)
            XCTAssertGreaterThanOrEqual(runs.filter { $0.lowerBound >= 4 }.count, 2,
                                        "\(name): an icon, then the title; marks at \(runs)")
        }
        app.typeKey(.escape, modifierFlags: [])
    }
}
