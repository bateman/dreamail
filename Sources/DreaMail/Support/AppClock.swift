import Foundation

/// "Now" for the demo mailbox and the thread list's dates. UI tests
/// (`DREAMAIL_UI_TEST=1`) pin it to noon of the day the app launched: a
/// run that crossed midnight regrouped the list ("Today" became
/// "Yesterday") under a test's feet, and the row it held went stale (CI,
/// 4 December 2026). Noon keeps the demo's hours-ago messages on the same
/// day whatever the hour on the runner. The Calendar panel has its own
/// fixed hours for UI tests (8:00 view, 9:00 new event).
enum AppClock {
    static let pinned = pin(environment: ProcessInfo.processInfo.environment, launch: Date())

    static func pin(environment: [String: String], launch: Date,
                    calendar: Calendar = .current) -> Date? {
        guard environment["DREAMAIL_UI_TEST"] == "1" else { return nil }
        return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: launch)
    }

    static var now: Date { pinned ?? Date() }
}
