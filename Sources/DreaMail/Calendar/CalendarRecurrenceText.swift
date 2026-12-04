import Foundation

// A series' rule in words, as Google Calendar's editor shows it in its
// "Repeat" menu: "Weekly on Monday, Wednesday, Friday", "Every 2 weeks on
// Tuesday", "Monthly on the first Monday", "Annually on December 4", with
// ", until Dec 31, 2026" or ", 5 times". Only the rules this code can say
// exactly are described; any other is nil, and the menu says "Custom…".
// Foundation only; English, as the rest of the app; no request.

enum CalendarRecurrenceText {
    /// Monday first, as Google Calendar lists the days.
    private static let weekdayOrder = [1, 2, 3, 4, 5, 6, 0]
    private static let weekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August",
                                     "September", "October", "November", "December"]
    private static let ordinals = [1: "first", 2: "second", 3: "third", 4: "fourth", 5: "fifth", -1: "last"]

    /// The parts a description can carry; any other part (BYSETPOS,
    /// BYHOUR, BYYEARDAY…) is a custom rule.
    private static let describable: Set<String> = ["FREQ", "INTERVAL", "COUNT", "UNTIL", "BYDAY", "BYMONTHDAY",
                                                   "BYMONTH", "WKST"]

    /// The series' `recurrence` lines in words; nil for none, for several
    /// rules or dates (RDATE), or for a rule not said exactly here. EXDATE
    /// lines (deleted events) do not change the words, as on the web.
    /// `start` is an event of the series, in `zone`, the series' own: the
    /// weekday, day or date a rule without BYDAY, BYMONTHDAY or BYMONTH
    /// repeats on.
    static func describe(_ lines: [String], start: Date, zone: TimeZone) -> String? {
        let rules = lines.filter { $0.uppercased().hasPrefix("RRULE:") }
        let others = lines.filter { !$0.uppercased().hasPrefix("RRULE:") && !$0.uppercased().hasPrefix("EXDATE") }
        guard rules.count == 1, others.isEmpty, let rule = CalendarRecurrenceSplit.Rule(rules[0]),
              rule.parts.allSatisfy({ describable.contains($0.key) }),
              let byDay = rule.byDay, let byMonthDay = rule.byMonthDay, let byMonth = rule.byMonth,
              rule["COUNT"] == nil || rule["UNTIL"] == nil else { return nil }
        if let raw = rule["INTERVAL"], Int(raw).map({ (1...CalendarRecurrenceSplit.Rule.maxNumber).contains($0) })
            != true { return nil }
        let interval = rule.interval
        let day = CalendarRecurrenceSplit.Day(start, in: zone)
        let body: String
        switch rule.freq {
        case "DAILY":
            guard byDay.isEmpty, byMonthDay.isEmpty, byMonth.isEmpty else { return nil }
            body = interval == 1 ? "Daily" : "Every \(interval) days"
        case "WEEKLY":
            guard byMonthDay.isEmpty, byMonth.isEmpty, byDay.allSatisfy({ $0.ordinal == nil }) else { return nil }
            let days = Set(byDay.isEmpty ? [day.weekday] : byDay.map(\.weekday))
            if interval == 1, days == [1, 2, 3, 4, 5], rule["COUNT"] == nil, rule["UNTIL"] == nil {
                return "Every weekday (Monday to Friday)"
            }
            let names = days.count == 7 ? "all days"
                : weekdayOrder.filter(days.contains).map { weekdayNames[$0] }.joined(separator: ", ")
            body = (interval == 1 ? "Weekly" : "Every \(interval) weeks") + " on " + names
        case "MONTHLY":
            guard byMonth.isEmpty else { return nil }
            let on: String
            if byDay.isEmpty {
                guard byMonthDay.count <= 1 else { return nil }
                let n = byMonthDay.first ?? day.day
                if n == -1 { on = "the last day" } else if n > 0 { on = "day \(n)" } else { return nil }
            } else {
                guard byMonthDay.isEmpty, byDay.count == 1, let ordinal = byDay[0].ordinal,
                      let word = ordinals[ordinal] else { return nil }
                on = "the \(word) \(weekdayNames[byDay[0].weekday])"
            }
            body = (interval == 1 ? "Monthly" : "Every \(interval) months") + " on " + on
        case "YEARLY":
            guard byDay.isEmpty, byMonth.count <= 1, byMonthDay.count <= 1,
                  byMonthDay.allSatisfy({ $0 > 0 }) else { return nil }
            let month = byMonth.first ?? day.month
            let date = byMonthDay.first ?? day.day
            guard date <= CalendarRecurrenceSplit.Day.daysIn(2000, month) else { return nil }
            body = (interval == 1 ? "Annually" : "Every \(interval) years") + " on \(monthNames[month - 1]) \(date)"
        default:
            return nil
        }
        if let count = rule.count {
            guard (1...CalendarRecurrenceSplit.Rule.maxNumber).contains(count) else { return nil }
            return body + (count == 1 ? ", once" : ", \(count) times")
        }
        if let until = rule["UNTIL"] {
            guard let last = untilDay(until, zone: zone) else { return nil }
            return body + ", until " + short(last)
        }
        return body
    }

    /// The day `UNTIL` names: a DATE, a UTC time (read in the series'
    /// zone), or a floating local time.
    static func untilDay(_ text: String, zone: TimeZone) -> CalendarRecurrenceSplit.Day? {
        if text.uppercased().hasSuffix("Z") {
            return CalendarRecurrenceSplit.parseUTC(text).map { CalendarRecurrenceSplit.Day($0, in: zone) }
        }
        return CalendarRecurrenceSplit.Day(String(text.prefix(8)))
    }

    /// "Dec 31, 2026".
    private static func short(_ day: CalendarRecurrenceSplit.Day) -> String {
        "\(monthNames[day.month - 1].prefix(3)) \(day.day), \(day.year)"
    }
}
