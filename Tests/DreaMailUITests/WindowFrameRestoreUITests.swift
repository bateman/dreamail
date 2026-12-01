import AppKit
import XCTest

/// A resized main window comes back at that size after a relaunch.
/// A UI-test launch clears the saved frame (`UITestLaunchDefaults`), so the
/// first launch opens at the default size whatever an earlier test left, and
/// the relaunch asks to keep it.
final class WindowFrameRestoreUITests: XCTestCase {
    private func launch(keepDefaults: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DREAMAIL_DEMO"] = "1"
        app.launchEnvironment["DREAMAIL_UI_TEST"] = "1"
        if keepDefaults { app.launchEnvironment["DREAMAIL_UI_TEST_KEEP_DEFAULTS"] = "1" }
        // The short label list: a ~70-row sidebar makes every query slow.
        app.launchEnvironment["DREAMAIL_DEMO_LABELS"] = "small"
        app.launchArguments += ["-accentColor", ""]
        app.launch()
        return app
    }

    /// Drags the bottom-right corner by `delta` points.
    private func dragCorner(of window: XCUIElement, by delta: CGVector) {
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
        corner.withOffset(CGVector(dx: -2, dy: -2))
            .press(forDuration: 0.2,
                   thenDragTo: corner.withOffset(
                       CGVector(dx: -2 + delta.dx, dy: -2 + delta.dy)))
    }

    func testResizedWindowReopensAtSameSize() {
        let first = launch()
        let window = first.windows.firstMatch
        XCTAssertTrue(window.appears(timeout: 10))
        let original = window.frame

        // The frame reset works: a first launch opens at the default width
        // (1200 pt, or the screen's visible width where that is less: 1024
        // on CI), not at what an earlier test left.
        let defaultWidth = min(1_200, NSScreen.main?.visibleFrame.width ?? 1_200)
        XCTAssertEqual(original.width, defaultWidth, accuracy: 2, "the window opens at the default width")
        addTeardownBlock { first.terminate() }

        dragCorner(of: window, by: CGVector(dx: -40, dy: -30))
        let after = window.frame
        XCTAssertTrue(after.width <= original.width - 20 || after.height <= original.height - 20,
                      "window did not resize: \(original) -> \(after)")
        first.terminate()

        let second = launch(keepDefaults: true)
        addTeardownBlock { second.terminate() }
        let reopened = second.windows.firstMatch
        XCTAssertTrue(reopened.appears(timeout: 10))
        XCTAssertEqual(reopened.frame.width, after.width, accuracy: 2)
        XCTAssertEqual(reopened.frame.height, after.height, accuracy: 2)
    }
}
