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
    /// A mouse drag from here to `end`. On macOS 27
    /// `press(forDuration:thenDragTo:)` does not drag and
    /// `click(forDuration:thenDragTo:)` does (CONTRIBUTING.md). Every drag in
    /// the suite goes through here.
    func drag(to end: XCUICoordinate, holding seconds: TimeInterval = 0.2) {
        click(forDuration: seconds, thenDragTo: end)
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
