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
    /// Opens the main window at the same frame on every launch. AppKit's
    /// saved window frame (`NSWindow Frame main-AppWindow-1`) outlives a
    /// launch, on purpose (WindowFrameRestoreUITests), so a test that
    /// narrowed or moved the window left it so for the next classes of
    /// its CI shard: 964 pt wide instead of 1024 (ListSearchField and
    /// SplitDivider runs), dragged off the origin, or short. Which classes
    /// share a shard changes with every added test, so the same test passed
    /// and failed on one commit. A launch argument beats the saved value for
    /// this launch only. Call before `launch()`. 0 80: x and y (from the
    /// screen's bottom) of the 1024 x 640 frame the app opens at on CI.
    func pinWindowFrame() {
        launchArguments += ["-NSWindow Frame main-AppWindow-1", "0 80 1024 640"]
    }
}
