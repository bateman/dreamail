import Foundation

/// Preset send times for schedule-send, plus display
/// helpers. Pure date math so it's unit-testable.
enum SendSchedule: CaseIterable {
    case tomorrowMorning    // tomorrow 8:00 AM
    case tomorrowAfternoon  // tomorrow 1:00 PM
    case mondayMorning      // next Monday 8:00 AM (a week out if today is Monday)

    var title: String {
        switch self {
        case .tomorrowMorning: return "Tomorrow morning"
        case .tomorrowAfternoon: return "Tomorrow afternoon"
        case .mondayMorning: return "Monday morning"
        }
    }

    func date(after now: Date = Date(), calendar cal: Calendar = .current) -> Date {
        switch self {
        case .tomorrowMorning:
            let day = cal.date(byAdding: .day, value: 1, to: now)!
            return cal.date(bySettingHour: 8, minute: 0, second: 0, of: day)!
        case .tomorrowAfternoon:
            let day = cal.date(byAdding: .day, value: 1, to: now)!
            return cal.date(bySettingHour: 13, minute: 0, second: 0, of: day)!
        case .mondayMorning:
            var day = cal.date(byAdding: .day, value: 1, to: now)!
            while cal.component(.weekday, from: day) != 2 {  // 2 = Monday
                day = cal.date(byAdding: .day, value: 1, to: day)!
            }
            return cal.date(bySettingHour: 8, minute: 0, second: 0, of: day)!
        }
    }

    /// "today at 5:30 PM", "tomorrow at 8:00 AM", "Monday, Jul 6 at 8:00 AM".
    static func describe(_ date: Date, relativeTo now: Date = Date(),
                         calendar cal: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDate(date, inSameDayAs: now) { return "today at \(time)" }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now),
           cal.isDate(date, inSameDayAs: tomorrow) { return "tomorrow at \(time)" }
        let day = date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        return "\(day) at \(time)"
    }

    // MARK: The Schedule send menu and "Pick date & time" (Gmail web)

    /// The menu's preset rows in Gmail's order. Gmail does not document
    /// when each row shows; the three rows are as observed in Gmail web
    /// (Dec 2026). A row due at the same time as one above it goes (on a
    /// Sunday "Monday morning" is tomorrow morning).
    static func presets(after now: Date = Date(),
                        calendar cal: Calendar = .current) -> [(preset: SendSchedule, date: Date)] {
        var rows: [(preset: SendSchedule, date: Date)] = []
        for preset in allCases {
            let date = preset.date(after: now, calendar: cal)
            if !rows.contains(where: { $0.date == date }) { rows.append((preset, date)) }
        }
        return rows
    }

    /// The menu header's zone name, as Gmail writes it ("Central European
    /// Standard Time", the summer name in summer).
    static func timeZoneName(_ zone: TimeZone = .current, at date: Date = Date(),
                             locale: Locale = .current) -> String {
        let style: NSTimeZone.NameStyle = zone.isDaylightSavingTime(for: date) ? .daylightSaving : .standard
        return zone.localizedName(for: style, locale: locale) ?? zone.identifier
    }

    /// A row's date on the right: "Dec 10, 8:00 AM".
    static func menuDate(_ date: Date, calendar cal: Calendar = .current) -> String {
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
        style.calendar = cal
        style.timeZone = cal.timeZone
        return date.formatted(style)
    }

    /// "Pick date & time" opens on now, to the minute (Gmail's dialog).
    static func pickDefault(now: Date = Date(), calendar cal: Calendar = .current) -> Date {
        cal.dateInterval(of: .minute, for: now)?.start ?? now
    }

    /// A picked time is refused once its minute has passed.
    static func isSchedulable(_ date: Date, now: Date = Date(),
                              calendar cal: Calendar = .current) -> Bool {
        date >= pickDefault(now: now, calendar: cal)
    }

    /// The day of `day` at the hour and minute of `time`.
    static func combine(day: Date, time: Date, calendar cal: Calendar = .current) -> Date? {
        let clock = cal.dateComponents([.hour, .minute], from: time)
        return cal.date(bySettingHour: clock.hour ?? 0, minute: clock.minute ?? 0, second: 0, of: day)
    }

    /// The dialog's two fields: "Dec 9, 2026" and "9:16 PM" in the user's
    /// locale. Parsing is lenient, so "dec 9 2026" or "21:16" also work.
    static func dateFieldFormatter(_ cal: Calendar = .current) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.dateStyle = .medium
        f.timeStyle = .none
        f.isLenient = true
        return f
    }

    static func timeFieldFormatter(_ cal: Calendar = .current) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.dateStyle = .none
        f.timeStyle = .short
        f.isLenient = true
        return f
    }
}
