import AppKit
import XCTest

/// Opens the test runner's CoreGraphics connection before any UI test runs.
///
/// With XCTest's automatic screen recording off (DreaMailUITests scheme,
/// `captureScreenshotsAutomatically: false`), nothing in the runner did
/// that any more. A fresh runner whose first event was a key sent to the
/// app then aborted with "Assertion failed: (did_initialize), function
/// CGS_REQUIRE_INIT, file CGInitialization.c, line 44." (CI job
/// 145150346739, AccentColorUITests, three runners in a row). Reading the
/// screens once initialises the connection.
///
/// The test bundle's principal class (`INFOPLIST_KEY_NSPrincipalClass` in
/// project.yml): XCTest creates it when the bundle loads.
@objc(DreaMailUITestBundleObserver)
final class UITestBundleObserver: NSObject, XCTestObservation {
    override init() {
        super.init()
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    func testBundleWillStart(_ testBundle: Bundle) {
        MainActor.assumeIsolated {
            _ = NSScreen.screens
        }
    }
}
