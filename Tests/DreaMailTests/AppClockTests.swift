import XCTest

/// UI tests pin "now" to noon of the launch day, so a run that crosses
/// midnight does not regroup the thread list under a test.
final class AppClockTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    func testRealClockOutsideUITests() {
        XCTAssertNil(AppClock.pin(environment: [:], launch: date("2026-12-03T23:59:00Z"), calendar: utc))
        XCTAssertNil(AppClock.pin(environment: ["DREAMAIL_UI_TEST": "0"], launch: date("2026-12-03T23:59:00Z"),
                                     calendar: utc))
    }

    func testUITestsPinNoonOfTheLaunchDay() {
        for launch in ["2026-12-03T00:01:00Z", "2026-12-03T06:30:00Z", "2026-12-03T23:59:00Z"] {
            XCTAssertEqual(AppClock.pin(environment: ["DREAMAIL_UI_TEST": "1"], launch: date(launch), calendar: utc),
                           date("2026-12-03T12:00:00Z"), launch)
        }
    }
}
