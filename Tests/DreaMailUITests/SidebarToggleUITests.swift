import AppKit
import XCTest

/// The toolbar's sidebar button and ⌃⌘S both hide and show the sidebar.
final class SidebarToggleUITests: XCTestCase {
    private func gone(_ element: XCUIElement) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while element.exists, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return !element.exists
    }

    func testButtonAndShortcutToggleSidebar() {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane"]
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()

        let button = app.buttons["sidebarToggle"].firstMatch
        let starred = app.descendants(matching: .any)
            .matching(identifier: "sidebar.starred").firstMatch
        XCTAssertTrue(button.appears(timeout: 10), "sidebar button must exist")

        // The sidebar starts hidden.
        XCTAssertFalse(starred.exists)
        XCTAssertEqual(button.label, "Show Sidebar")
        button.click()
        XCTAssertTrue(starred.appears(timeout: 5), "click must show the sidebar")
        XCTAssertEqual(button.label, "Hide Sidebar")
        button.click()
        XCTAssertTrue(gone(starred), "click must hide the sidebar")

        app.typeKey("s", modifierFlags: [.control, .command])
        XCTAssertTrue(starred.appears(timeout: 5), "⌃⌘S must show the sidebar")
        app.typeKey("s", modifierFlags: [.control, .command])
        XCTAssertTrue(gone(starred), "⌃⌘S must hide the sidebar")
    }

    /// Exactly one sidebar button in the toolbar, ours, in every layout and
    /// with the sidebar shown or hidden: the system toggle of
    /// `NavigationSplitView` (tooltip "Hide Sidebar", without ⌃⌘S) stayed
    /// beside ours (owner's report). Hovering it opens a help tag.
    /// The tag's text is not checked here: on the CI runners XCUITest sees
    /// the tag appear but reads no text in it, even for compose's "Schedule
    /// send" arrow, whose tooltip the owner sees on the Mac (control read,
    /// run 47425192250, job 145363853059: `(empty tag, 0 children)` for it
    /// and for all six cases here). The text is checked on the source
    /// (AppShortcutTooltipTests) and by hand (C-150).
    /// A screenshot of the toolbar is kept for each layout and state, and
    /// one of the window with the tag up.
    func testOneSidebarButtonWithShortcutInEveryLayout() {
        // List: the reading pane hidden.
        XCTContext.runActivity(named: "List") { _ in
            let app = launch(["-readingPaneHidden", "YES"])
            checkBothStates(app, layout: "list")
        }
        // Three panes: the CI screen (1024 pt) is narrower than the default
        // threshold, lowered for this launch.
        XCTContext.runActivity(named: "Three panes") { _ in
            let app = launch(["-readingPaneHidden", "NO"], env: ["DREAMAIL_THREE_PANE_MIN_WIDTH": "600"])
            checkBothStates(app, layout: "three panes")
        }
        // Compact: reading pane on, window under the threshold, a
        // conversation open in place of the list.
        XCTContext.runActivity(named: "Compact conversation") { _ in
            let app = launch(["-readingPaneHidden", "NO"], env: ["DREAMAIL_THREE_PANE_MIN_WIDTH": "5000"])
            let row = app.descendants(matching: .any)
                .matching(identifier: "threadRow.you@example.com:t1").firstMatch
            if !app.buttons["compactBackButton"].exists {
                XCTAssertTrue(row.appears(timeout: 10), "a conversation to open")
                row.click()
            }
            XCTAssertTrue(app.buttons["compactBackButton"].appears(timeout: 5), "compact layout")
            checkBothStates(app, layout: "compact")
        }
    }

    private func launch(_ arguments: [String], env: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        for (key, value) in env { app.launchEnvironment[key] = value }
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-accentColor", "",
                                "-NSQuitAlwaysKeepsWindows", "NO",
                                "-threadOpenStyle", "readingPane"] + arguments
        app.terminate()
        app.launch()
        addTeardownBlock { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.appears(timeout: 10))
        app.activate()
        return app
    }

    /// The sidebar starts hidden: checks that state, shows it, checks again.
    private func checkBothStates(_ app: XCUIApplication, layout: String) {
        let ours = app.buttons["sidebarToggle"].firstMatch
        XCTAssertTrue(ours.appears(timeout: 10), "\(layout): our sidebar button")
        checkToolbar(app, layout: layout, label: "Show Sidebar")
        ours.click()
        XCTAssertTrue(UITestWait.until(5) { ours.label == "Hide Sidebar" }, "\(layout): the sidebar shows")
        checkToolbar(app, layout: layout, label: "Hide Sidebar")
        ours.click()
        XCTAssertTrue(UITestWait.until(5) { ours.label == "Show Sidebar" }, "\(layout): the sidebar hides")
    }

    private func checkToolbar(_ app: XCUIApplication, layout: String, label: String) {
        let window = app.windows.firstMatch
        let state = "\(layout), \(label == "Show Sidebar" ? "sidebar hidden" : "sidebar shown")"
        // Let the toolbar settle after the change, then keep its picture.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attachToolbar(window, state)

        // Any button in the title bar that toggles the sidebar: ours
        // (`sidebarToggle`) or the system one, whatever its label or
        // identifier on this macOS. Not the sidebar's rows or the collapsed
        // sidebar's icon strip (`sidebar.…`, `sidebarStrip.…`), lower down.
        let sidebarish = NSPredicate(format: """
            (identifier CONTAINS[c] 'sidebar' OR label CONTAINS[c] 'sidebar' OR title CONTAINS[c] 'sidebar')
            AND NOT (identifier BEGINSWITH 'sidebar.') AND NOT (identifier BEGINSWITH 'sidebarStrip.')
            """)
        let top = window.frame.minY + 60
        let buttons = window.buttons.matching(sidebarish).allElementsBoundByIndex
            .filter { $0.exists && !$0.frame.isEmpty && $0.frame.minY < top }
        let found = buttons.map { "\($0.identifier)|\($0.label)" }
        XCTAssertEqual(buttons.count, 1, "\(state): one sidebar button in the toolbar, found \(found)")

        let ours = app.buttons["sidebarToggle"].firstMatch
        XCTAssertEqual(ours.label, label, state)
        checkPlacement(app, ours, state: state, sidebarShown: label == "Hide Sidebar")
        XCTAssertTrue(helpTagAppears(over: ours, in: app, record: state), "\(state): no help tag on hover")
    }

    /// The button sits where the system toggle sat before #232: with the
    /// sidebar shown, at the trailing edge of the sidebar column, against
    /// the divider; hidden, right after the window buttons. Always on the
    /// window buttons' row and before every other toolbar item. After #232
    /// it sat in the list column, beside the view's title.
    private func checkPlacement(_ app: XCUIApplication, _ ours: XCUIElement,
                                state: String, sidebarShown: Bool) {
        let window = app.windows.firstMatch
        // The green button is `FullScreenWindow` when the window can go full
        // screen, `ZoomWindow` otherwise (CI run 47443521061): the lights are
        // whichever of the window buttons exist.
        let lights = [XCUIIdentifierCloseWindow, XCUIIdentifierMinimizeWindow,
                      XCUIIdentifierZoomWindow, XCUIIdentifierFullScreenWindow]
            .map { window.buttons[$0] }
            .filter { $0.exists && !$0.frame.isEmpty }
            .map(\.frame)
            .reduce(CGRect.null) { $0.union($1) }
        XCTAssertFalse(lights.isNull, "\(state): the window buttons")
        let button = ours.frame
        XCTAssertEqual(button.width, 44, accuracy: 1, "\(state): 44 pt wide")
        XCTAssertLessThan(abs(button.midY - lights.midY), 20, "\(state): on the window buttons' row")
        if sidebarShown {
            // The sidebar column ends at the first divider.
            let divider = window.splitters.allElementsBoundByIndex
                .filter { $0.exists && $0.frame.width < 20 }
                .min { $0.frame.minX < $1.frame.minX }
            XCTAssertNotNil(divider, "\(state): the sidebar's divider")
            if let edge = divider?.frame.minX {
                XCTAssertTrue((0...16).contains(edge - button.maxX),
                              "\(state): the button must end within 16 pt of the sidebar column's "
                              + "right edge (edge \(edge), button \(button))")
            }
        } else {
            let gap = button.minX - lights.maxX
            XCTAssertTrue((0...40).contains(gap),
                          "\(state): the button must start within 40 pt after the window buttons "
                          + "(lights \(lights), button \(button), gap \(gap))")
        }

        // Every other item of the toolbar starts after it.
        let types: [XCUIElement.ElementType] = [.button, .staticText, .textField, .searchField,
                                                .popUpButton, .menuButton, .checkBox, .segmentedControl]
        let windowButtons: Set<String> = [XCUIIdentifierCloseWindow, XCUIIdentifierMinimizeWindow,
                                          XCUIIdentifierZoomWindow, XCUIIdentifierFullScreenWindow]
        var others: [String] = []
        var before: [String] = []
        for toolbar in window.toolbars.allElementsBoundByIndex {
            for type in types {
                for item in toolbar.descendants(matching: type).allElementsBoundByIndex {
                    guard item.exists, !item.frame.isEmpty,
                          item.identifier != "sidebarToggle",
                          !windowButtons.contains(item.identifier) else { continue }
                    let name = "\(item.identifier)|\(item.label)|\(item.frame)"
                    others.append(name)
                    if item.frame.minX < button.maxX - 1 { before.append(name) }
                }
            }
        }
        XCTAssertFalse(others.isEmpty, "\(state): other toolbar items to compare with")
        // The view's title, and so the glyph before it, comes after the
        // button. The glyph is hidden from accessibility: with three panes it
        // came first and pushed the button 56 pt from the window buttons (CI
        // run 47451220214), which the gap check above catches.
        let title = window.staticTexts.matching(NSPredicate(format: "label == 'Inbox' OR value == 'Inbox'"))
            .allElementsBoundByIndex.first { $0.exists && abs($0.frame.midY - lights.midY) < 20 }
        XCTAssertNotNil(title, "\(state): the view's title in the toolbar")
        if let title {
            XCTAssertGreaterThanOrEqual(title.frame.minX, button.maxX,
                                        "\(state): the title must come after the button (title \(title.frame))")
        }
        XCTAssertEqual(before, [], "\(state): toolbar items before or over the sidebar button")
    }

    /// Hovers `button` and waits for a help tag; keeps a screenshot of the
    /// window with the tag up.
    private func helpTagAppears(over button: XCUIElement, in app: XCUIApplication,
                                record name: String) -> Bool {
        let tag = app.descendants(matching: .helpTag).firstMatch
        let away = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // One more pass on a miss: on the runner the tag right after the
        // toggle's click sometimes never comes (run 47558398575); the
        // button must still show one.
        var appeared = false
        for _ in 0..<2 where !appeared {
            away.hover()
            _ = tag.waitForNonExistence(timeout: 5)
            button.hover()
            appeared = tag.appears(timeout: 5)
        }
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "tooltip, \(name)"
        shot.lifetime = .keepAlways
        add(shot)
        return appeared
    }

    /// The window's top 60 pt at full width, kept in the result bundle (CI
    /// uploads it as `sidebar-toolbar-screenshots`).
    private func attachToolbar(_ window: XCUIElement, _ state: String) {
        let shot = window.screenshot()
        var rect = CGRect(origin: .zero, size: shot.image.size)
        let attachment: XCTAttachment
        if let cg = shot.image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
           let crop = cg.cropping(to: CGRect(
               x: 0, y: 0, width: CGFloat(cg.width),
               height: min(60 * CGFloat(cg.width) / max(window.frame.width, 1), CGFloat(cg.height)))) {
            attachment = XCTAttachment(image: NSImage(cgImage: crop, size: .zero))
        } else {
            attachment = XCTAttachment(screenshot: shot)
        }
        attachment.name = "toolbar, \(state)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
