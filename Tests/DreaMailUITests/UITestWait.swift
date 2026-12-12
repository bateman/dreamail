import XCTest

/// Polls a condition on the main run loop; shared by the UI tests that wait
/// for an accessibility label to change.
enum UITestWait {
    static func until(_ timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }
}

extension XCUICoordinate {
    /// How long a drag holds the mouse down before it moves. A split view
    /// handles the mouse down only when the app gets to it: if that is after
    /// the hold and the move, the button is already up and nothing is
    /// dragged. With 0.2 s, a mouse down that reached the app 0.3 s late lost
    /// the drag 9 times in 10 (run 47333173705; 15 in 15 in run 47335145544),
    /// as in the rare divider failures on CI; it normally arrives within
    /// 40 ms. The app has no long-press action that a longer hold would start.
    static let dragHold: TimeInterval = 1.0

    /// A mouse drag from here to `end`. On macOS 27
    /// `press(forDuration:thenDragTo:)` does not drag and
    /// `click(forDuration:thenDragTo:)` does (CONTRIBUTING.md). Every drag in
    /// the suite goes through here, with `dragHold`.
    func drag(to end: XCUICoordinate, holding seconds: TimeInterval = XCUICoordinate.dragHold) {
        click(forDuration: seconds, thenDragTo: end)
    }
}

extension XCUIApplication {
    /// The app's measure of how late the last mouse down and up reached it
    /// (UI-test build only), for a divider drag that did not move.
    var dividerInputLag: String {
        let split = descendants(matching: .splitGroup)
            .matching(NSPredicate(format: "title BEGINSWITH %@", "input lag")).firstMatch
        return split.exists ? split.title : "no input lag measured"
    }
}

extension XCUIElement {
    /// `waitForExistence(timeout:)` without its first-poll delay: XCTest
    /// checks about a second after the call even when the element is already
    /// there (686 such waits cost about 700 s of a CI run). Same result and
    /// same timeout; an element already on screen returns at once.
    /// Not for "must be gone" checks (`XCTAssertFalse`): there the delay
    /// gives a closing element its time to go, so those keep
    /// `waitForExistence`.
    @discardableResult
    func appears(timeout: TimeInterval) -> Bool {
        exists || waitForExistence(timeout: timeout)
    }

    /// True once the element's frame is the same on two reads 0.5 s apart:
    /// a block being laid out again, or a toast sliding in, has not stopped
    /// moving, and a click at its frame misses it.
    func staysInPlace(timeout: TimeInterval = 10) -> Bool {
        var last = frame
        return UITestWait.until(timeout) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            defer { last = frame }
            return exists && frame == last
        }
    }
}

extension XCUIApplication {
    /// A point over the thread list, taken from a row now on screen. A wheel
    /// scroll goes to this point, never to a row: a row scrolled out of view
    /// has a zero frame and no hit point.
    func threadListPoint() -> XCUICoordinate? {
        let window = windows.firstMatch
        let rows = descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'threadRow.'"))
        guard let row = rows.allElementsBoundByIndex.first(where: {
            $0.frame.height > 0 && window.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        }) else { return nil }
        return window.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: row.frame.midX - window.frame.minX, dy: row.frame.midY - window.frame.minY))
    }
}

extension XCUIApplication {
    /// A point half way down the reading pane: between the rightmost
    /// divider and the window's right edge (the pane fills that span in
    /// both the three-pane and the compact layout). A wheel scroll there
    /// reaches the pane; an element scrolled out of view has a zero frame
    /// and no hit point, so it cannot place the scroll itself.
    func readingPanePoint() -> XCUICoordinate {
        let window = windows.firstMatch
        let left = window.splitters.allElementsBoundByIndex
            .filter { $0.exists && $0.frame.width < 20 }
            .map(\.frame.maxX).max() ?? window.frame.minX
        return window.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: (left + window.frame.maxX) / 2 - window.frame.minX,
                     dy: window.frame.height / 2))
    }
}

extension XCTestCase {
    /// Hovers `button` and waits for a help tag; keeps a screenshot of the
    /// window with the tag up.
    func helpTagAppears(over button: XCUIElement, in app: XCUIApplication,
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
}
