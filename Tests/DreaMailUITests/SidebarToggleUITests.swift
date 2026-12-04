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
    /// beside ours (owner's report). Its tooltip (AX help) names ⌃⌘S.
    /// A screenshot of the toolbar is kept for each layout and state.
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
        let expected = "\(label) (⌃⌘S)"
        let seen = helpTags(over: ours, in: app, waitingFor: expected)
        XCTAssertTrue(seen.contains(expected), "\(state): tooltip \(expected), help tags seen \(seen)")
    }

    /// The button's AX help, as macOS shows it: hovering opens the help tag.
    /// Waits for the expected text: a tag from an earlier hover can still be
    /// fading out. Returns every tag text seen, for the failure message.
    private func helpTags(over button: XCUIElement, in app: XCUIApplication,
                          waitingFor expected: String) -> [String] {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        button.hover()
        // One snapshot per poll: the tag is a short-lived window, and an
        // element bound by index can be gone by the time its label is read
        // ("No matches found for Descendants matching type HelpTag", train 3).
        // `snapshot()` throws instead of failing the test.
        // The tag's own label, title and value came back empty in every
        // layout, though AppKit shows no tag for an empty tooltip: the text is
        // read from the whole snapshot, the tag and its children (a help
        // tag's text is a static text inside it).
        func texts() -> [String] {
            guard let tag = try? app.descendants(matching: .helpTag).firstMatch.snapshot() else { return [] }
            func strings(_ s: XCUIElementSnapshot) -> [String] {
                [s.label, s.title, s.value as? String ?? ""].filter { !$0.isEmpty }
                    + s.children.flatMap(strings)
            }
            let found = strings(tag)
            return found.isEmpty ? ["(empty tag, \(tag.children.count) children)"] : found
        }
        _ = UITestWait.until(5) { texts().contains(expected) }
        return texts()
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
