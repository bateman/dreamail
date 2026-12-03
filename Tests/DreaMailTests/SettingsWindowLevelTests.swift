import AppKit
import XCTest

/// Settings above the mail only while DreaMail is active (DEC-122 note).
final class SettingsWindowLevelTests: XCTestCase {
    func testRaisedOnlyWhileTheAppIsActive() {
        XCTAssertEqual(SettingsWindowLevel.level(appActive: true), .floating)
        XCTAssertEqual(SettingsWindowLevel.level(appActive: false), .normal)
    }
}
