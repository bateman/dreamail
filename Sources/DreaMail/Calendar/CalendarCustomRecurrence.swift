import Foundation

// Google Calendar's "Custom recurrence" dialog, as in Gmail on the web
// (DEC-132): its choices, the RRULE they make and an RRULE read back into
// them. The view is `CalendarRecurrenceDialog`; this part is pure, so unit
// tests drive both directions. Foundation only; no request.
//
// - "Repeat every" N day / week / month / year: FREQ, and INTERVAL when N > 1.
// - "Repeat on" (week): BYDAY, Monday first, as Google writes it.
// - Month: the start's day of the month (BYMONTHDAY) or its nth weekday
//   (BYDAY with an ordinal; "last" when the start is in the month's last
//   seven days).
// - "Ends": never, on a day (UNTIL: a DATE for an all-day event, else the
//   end of that day in the event's zone, in UTC, as RFC 5545 asks), or
//   after N occurrences (COUNT).
// - A rule the dialog cannot hold exactly (BYSETPOS, several months, a day
//   other than the start's…) is not read: the dialog opens on its defaults
//   and the rule changes only if the user presses Done.

struct CalendarCustomRecurrence: Equatable, Sendable {
    typealias Day = CalendarRecurrenceSplit.Day

    enum Unit: String, CaseIterable, Sendable {
        case day, week, month, year

        var freq: String {
            switch self {
            case .day: return "DAILY"
            case .week: return "WEEKLY"
            case .month: return "MONTHLY"
            case .year: return "YEARLY"
            }
        }

        /// "week" for 1, "weeks" for more, as Google's menu.
        func name(_ count: Int) -> String { count == 1 ? rawValue : rawValue + "s" }

        init?(freq: String) {
            guard let unit = Self.allCases.first(where: { $0.freq == freq.uppercased() }) else { return nil }
            self = unit
        }
    }

    /// What a monthly rule repeats on, after the start.
    enum MonthlyOn: Hashable, Sendable {
        /// The start's day of the month: BYMONTHDAY.
        case dayOfMonth
        /// The start's nth weekday (a fifth one is the last): BYDAY=2MO.
        case weekday
        /// The start's weekday, the month's last one: BYDAY=-1MO.
        case lastWeekday
    }

    enum Ends: Equatable, Sendable {
        case never
        /// The last day an event may fall on, in the event's zone.
        case on(Day)
        case after(Int)
    }

    var interval = 1
    var unit: Unit = .week
    /// 0 = Sunday … 6 = Saturday; a weekly rule's days.
    var weekdays: Set<Int>
    var monthlyOn: MonthlyOn = .dayOfMonth
    var ends: Ends = .never
    /// A rule's own WKST, kept as it was: it changes which weeks an
    /// "every 2 weeks" rule takes. Not shown in the dialog.
    var weekStart: String?

    /// The numbers the dialog takes (Gmail's fields have three digits).
    static let intervals = 1...999
    static let counts = 1...999

    /// Monday first, as Google Calendar lists and writes the days.
    static let mondayFirst = [1, 2, 3, 4, 5, 6, 0]
    static let dayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let ordinalWords = [1: "first", 2: "second", 3: "third", 4: "fourth", -1: "last"]

    /// Gmail's dialog on a rule that does not repeat yet: every week on the
    /// start's weekday, never ending.
    init(start: Date, zone: TimeZone) {
        weekdays = [Day(start, in: zone).weekday]
    }

    // MARK: Start

    /// The start's nth weekday in its month; a fifth one is the last (-1).
    static func ordinal(of day: Day) -> Int {
        let n = (day.day - 1) / 7 + 1
        return n > 4 ? -1 : n
    }

    /// The start is its weekday's last in the month.
    static func isLast(_ day: Day) -> Bool { day.day + 7 > Day.daysIn(day.year, day.month) }

    /// The month choices for `start`, in the dialog's menu order, with their
    /// words: "Monthly on day 7", "Monthly on the first Monday", and "Monthly
    /// on the last Monday" when the start is the month's last one.
    static func monthlyChoices(start: Date, zone: TimeZone) -> [(MonthlyOn, String)] {
        let day = Day(start, in: zone)
        let name = dayNames[day.weekday]
        let n = ordinal(of: day)
        var out: [(MonthlyOn, String)] = [(.dayOfMonth, "Monthly on day \(day.day)")]
        if n > 0 { out.append((.weekday, "Monthly on the \(ordinalWords[n] ?? "") \(name)")) }
        if isLast(day) { out.append((.lastWeekday, "Monthly on the last \(name)")) }
        return out
    }

    /// The "On" date Gmail's dialog offers before one is picked: three
    /// months after the start.
    static func defaultEndDay(start: Date, zone: TimeZone) -> Day {
        let calendar = Day.calendar(zone)
        return Day(calendar.date(byAdding: .month, value: 3, to: start) ?? start, in: zone)
    }

    // MARK: Rule

    /// The rule's line. `zone` is the event's (an all-day event's is the
    /// display zone, where its days are), as the editor's presets use.
    func rule(start: Date, zone: TimeZone, allDay: Bool) -> String {
        let day = Day(start, in: zone)
        var parts = ["FREQ=\(unit.freq)"]
        if let weekStart { parts.append("WKST=\(weekStart)") }
        if interval > 1 { parts.append("INTERVAL=\(interval)") }
        switch unit {
        case .week:
            let days = weekdays.isEmpty ? [day.weekday] : weekdays
            let codes = Self.mondayFirst.filter(days.contains).map { CalendarRecurrenceSplit.weekdayCodes[$0] }
            parts.append("BYDAY=" + codes.joined(separator: ","))
        case .month:
            let code = CalendarRecurrenceSplit.weekdayCodes[day.weekday]
            switch monthlyOn {
            case .dayOfMonth: parts.append("BYMONTHDAY=\(day.day)")
            case .weekday: parts.append("BYDAY=\(Self.ordinal(of: day))\(code)")
            case .lastWeekday: parts.append("BYDAY=-1\(code)")
            }
        case .day, .year:
            break
        }
        switch ends {
        case .never: break
        case .after(let count): parts.append("COUNT=\(count)")
        case .on(let last): parts.append("UNTIL=" + Self.until(last, zone: zone, allDay: allDay))
        }
        return "RRULE:" + parts.joined(separator: ";")
    }

    /// UNTIL for the last day: a DATE for an all-day event; else the day's
    /// last second in the event's zone, in UTC (Gmail writes the same).
    static func until(_ day: Day, zone: TimeZone, allDay: Bool) -> String {
        guard !allDay, let end = day.date(at: (23, 59, 59), in: zone) else { return day.description }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f.string(from: end)
    }

    /// The parts the dialog can hold.
    private static let held: Set<String> = ["FREQ", "INTERVAL", "COUNT", "UNTIL", "BYDAY", "BYMONTHDAY",
                                            "BYMONTH", "WKST"]

    /// `line` in the dialog's terms, for a series starting at `start` in
    /// `zone`; nil when the dialog cannot show it exactly.
    init?(rule line: String, start: Date, zone: TimeZone) {
        guard let rule = CalendarRecurrenceSplit.Rule(line), let unit = Unit(freq: rule.freq),
              rule.parts.allSatisfy({ Self.held.contains($0.key) }),
              let byDay = rule.byDay, let byMonthDay = rule.byMonthDay, let byMonth = rule.byMonth,
              rule["COUNT"] == nil || rule["UNTIL"] == nil else { return nil }
        let day = Day(start, in: zone)
        self.init(start: start, zone: zone)
        self.unit = unit
        if let raw = rule["INTERVAL"] {
            guard let n = Int(raw), Self.intervals.contains(n) else { return nil }
            interval = n
        }
        if let raw = rule["WKST"] {
            guard CalendarRecurrenceSplit.weekdayCodes.contains(raw.uppercased()) else { return nil }
            weekStart = raw.uppercased()
        }
        switch unit {
        case .day:
            guard byDay.isEmpty, byMonthDay.isEmpty, byMonth.isEmpty else { return nil }
        case .week:
            guard byMonthDay.isEmpty, byMonth.isEmpty, byDay.allSatisfy({ $0.ordinal == nil }) else { return nil }
            if !byDay.isEmpty { weekdays = Set(byDay.map(\.weekday)) }
        case .month:
            guard byMonth.isEmpty else { return nil }
            if byDay.isEmpty {
                guard byMonthDay.isEmpty || byMonthDay == [day.day] else { return nil }
                monthlyOn = .dayOfMonth
            } else {
                guard byMonthDay.isEmpty, byDay.count == 1, byDay[0].weekday == day.weekday,
                      let n = byDay[0].ordinal else { return nil }
                if n == Self.ordinal(of: day) {
                    monthlyOn = n == -1 ? .lastWeekday : .weekday
                } else if n == -1, Self.isLast(day) {
                    monthlyOn = .lastWeekday
                } else {
                    return nil
                }
            }
        case .year:
            guard byDay.isEmpty, byMonth.isEmpty || byMonth == [day.month],
                  byMonthDay.isEmpty || byMonthDay == [day.day] else { return nil }
        }
        if let raw = rule["COUNT"] {
            guard let n = Int(raw), Self.counts.contains(n) else { return nil }
            ends = .after(n)
        } else if let raw = rule["UNTIL"] {
            guard let last = CalendarRecurrenceText.untilDay(raw, zone: zone) else { return nil }
            ends = .on(last)
        }
    }

    /// Done is offered: an "On" day not before the start's.
    func isValid(start: Date, zone: TimeZone) -> Bool {
        if case .on(let last) = ends { return last >= Day(start, in: zone) }
        return true
    }

    // MARK: Editor

    /// What the dialog opens on, and whether that is a rule the draft
    /// already has (Done without a change then changes nothing; on Gmail's
    /// defaults Done sets them, as Gmail does).
    struct Opened: Equatable, Sendable {
        var value: CalendarCustomRecurrence
        var fromRule: Bool
    }

    /// What the dialog opens on, for the editor's draft: the custom rule
    /// already chosen; else the preset picked (a new event, or an existing
    /// one whose menu changed); else an existing series' own rule; else
    /// Gmail's defaults. On an existing series an end is never dropped
    /// unseen: a value without one takes the series' UNTIL or COUNT, as a
    /// preset keeps it. `zone` is the editor's (`CalendarEventEditor`).
    static func prefill(_ draft: CalendarEventDraft, existing: Bool, zone: TimeZone) -> Opened {
        let seriesRules = (draft.recurrence ?? []).filter { $0.uppercased().hasPrefix("RRULE:") }
        if var custom = draft.custom {
            // The start moved to a fifth weekday: the menu lists "last".
            if custom.monthlyOn == .weekday, ordinal(of: Day(draft.start, in: zone)) == -1 {
                custom.monthlyOn = .lastWeekday
            }
            return Opened(value: custom, fromRule: true)
        }
        let line: String?
        if !existing || draft.repeatEdited {
            line = draft.repeats.rule(start: draft.start, calendar: Day.calendar(zone))
        } else {
            let others = (draft.recurrence ?? []).filter {
                !$0.uppercased().hasPrefix("RRULE:") && !$0.uppercased().hasPrefix("EXDATE")
            }
            line = seriesRules.count == 1 && others.isEmpty ? seriesRules[0] : nil
        }
        let read = line.flatMap { CalendarCustomRecurrence(rule: $0, start: draft.start, zone: zone) }
        var value = read ?? CalendarCustomRecurrence(start: draft.start, zone: zone)
        if existing, value.ends == .never, let end = seriesEnd(seriesRules, zone: zone) { value.ends = end }
        return Opened(value: value, fromRule: read != nil)
    }

    /// The end of a series' first rule, in the dialog's terms; nil for
    /// none, or one the dialog cannot hold.
    static func seriesEnd(_ rules: [String], zone: TimeZone) -> Ends? {
        guard let rule = rules.lazy.compactMap(CalendarRecurrenceSplit.Rule.init).first else { return nil }
        if let raw = rule["UNTIL"] { return CalendarRecurrenceText.untilDay(raw, zone: zone).map { .on($0) } }
        if let count = rule.count, counts.contains(count) { return .after(count) }
        return nil
    }

    /// The draft after Done: the rule as chosen, unless it is a rule the
    /// draft already had, unchanged. On an existing event it is a picked
    /// rule (DEC-129: the whole series).
    static func applying(_ chosen: CalendarCustomRecurrence, opened: Opened,
                         to draft: CalendarEventDraft, existing: Bool) -> CalendarEventDraft {
        guard !(opened.fromRule && chosen == opened.value) else { return draft }
        var d = draft
        d.custom = chosen
        d.repeats = .never
        if existing { d.repeatEdited = true }
        return d
    }
}
