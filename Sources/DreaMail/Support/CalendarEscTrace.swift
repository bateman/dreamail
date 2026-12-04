import Foundation

/// Debug builds under the UI tests only: one stdout line per handler that
/// sees an Esc, or closes or rebuilds the panel's editor. Never event data.
enum CalendarEscTrace {
    static func log(_ line: @autoclosure () -> String) {
        #if DEBUG
        guard UITestCalendarProbe.isOn else { return }
        print("[esc-trace] \(line())")
        fflush(stdout)
        #endif
    }
}
