import Foundation

/// The date picker's month (behind `DREAMAIL_CALENDAR`): the weeks that cover
/// a month, starting on the user's first weekday, with the days of the
/// adjacent months that fill the first and last row. Pure, so it is tested
/// without a view.
enum CalendarMonthGrid {
    struct Cell: Equatable {
        /// The start of the day.
        let start: Date
        /// False for a day of the previous or next month (drawn grey).
        let inMonth: Bool
    }

    /// Never fewer rows than this, so the popover keeps its height from one
    /// month to the next (as Gmail's does); a month never needs more than 6.
    static let minimumRows = 5

    /// The rows of the month that contains `date`, seven days each.
    static func weeks(containing date: Date, calendar: Calendar) -> [[Cell]] {
        guard let month = calendar.dateInterval(of: .month, for: date) else { return [] }
        let lead = (calendar.component(.weekday, from: month.start) - calendar.firstWeekday + 7) % 7
        let length = calendar.range(of: .day, in: .month, for: month.start)?.count ?? 30
        let rows = max(minimumRows, (lead + length + 6) / 7)
        guard let first = calendar.date(byAdding: .day, value: -lead, to: month.start) else { return [] }
        var cells: [Cell] = []
        for offset in 0..<(rows * 7) {
            guard let day = calendar.date(byAdding: .day, value: offset, to: first) else { return [] }
            let start = calendar.startOfDay(for: day)
            cells.append(Cell(start: start, inMonth: calendar.isDate(start, equalTo: month.start,
                                                                     toGranularity: .month)))
        }
        return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
    }

    /// The weekday initials, first weekday first ("M T W T F S S" for Monday).
    static func weekdayInitials(calendar: Calendar) -> [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        guard symbols.count == 7 else { return [] }
        let first = calendar.firstWeekday - 1
        return (0..<7).map { symbols[(first + $0) % 7] }
    }

    /// The first day of the month `months` away from the one containing `date`.
    static func month(_ months: Int, from date: Date, calendar: Calendar) -> Date {
        let start = calendar.dateInterval(of: .month, for: date)?.start ?? date
        return calendar.date(byAdding: .month, value: months, to: start) ?? start
    }

    /// "December 2026" in the user's locale.
    static func title(of date: Date, calendar: Calendar, locale: Locale = .current) -> String {
        format("MMMMy", date, calendar: calendar, locale: locale)
    }

    /// The day's full date for VoiceOver: "Wednesday, 2 December 2026".
    static func fullDate(_ date: Date, calendar: Calendar, locale: Locale = .current) -> String {
        format("EEEEdMMMMy", date, calendar: calendar, locale: locale)
    }

    /// The header button's short date: "Wed, 2 Dec".
    static func shortDate(_ date: Date, calendar: Calendar, locale: Locale = .current) -> String {
        format("EEEdMMM", date, calendar: calendar, locale: locale)
    }

    /// "2026-12-02", for accessibility identifiers (the calendar's own days).
    static func key(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func format(_ template: String, _ date: Date, calendar: Calendar,
                               locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}
