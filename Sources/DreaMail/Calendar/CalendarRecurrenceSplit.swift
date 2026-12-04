import Foundation

// "This and following events" (PR 5 of `docs/calendar-side-panel-analysis.md`,
// §10.5): the Calendar API has no operation for it, so the series is split
// as Google Calendar web does: the original series' rule ends just before
// the chosen instance (`UNTIL`), and a new series starts at that instance
// with the user's changes. This file is the pure part: reading and writing
// the `recurrence` lines. Foundation only; no request, no cache.
//
// - Days are compared as calendar days of the series' own zone: every
//   occurrence of a supported rule falls at the series' time of day, so a
//   day names an occurrence (no BYHOUR, no sub-daily FREQ).
// - The old series' `UNTIL` follows RFC 5545: a DATE for an all-day series,
//   UTC for a timed one (one second before the instance's original start).
// - `COUNT` is never kept beside `UNTIL` (RFC 5545 forbids both): the old
//   series takes `UNTIL`, the new one the occurrences left (`COUNT - k`),
//   `k` counted by expanding the rule (EXDATE does not change COUNT).
// - Only the rules Google Calendar's own editor makes are expanded or
//   remapped: DAILY, WEEKLY, MONTHLY, YEARLY with INTERVAL, BYDAY (with
//   ordinals in MONTHLY), BYMONTHDAY, BYMONTH, WKST. Anything else is
//   refused where the split would need it, never guessed.

enum CalendarRecurrenceSplit {
    /// A calendar day, without a zone.
    struct Day: Hashable, Comparable, Sendable, CustomStringConvertible {
        var year: Int
        var month: Int
        var day: Int

        init(year: Int, month: Int, day: Int) {
            self.year = year
            self.month = month
            self.day = day
        }

        /// The day `date` falls on in `zone`.
        init(_ date: Date, in zone: TimeZone) {
            let parts = Self.calendar(zone).dateComponents([.year, .month, .day], from: date)
            self.init(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
        }

        /// `yyyyMMdd` or `yyyy-MM-dd`.
        init?(_ text: String) {
            let digits = text.replacingOccurrences(of: "-", with: "")
            guard digits.count == 8, digits.allSatisfy(\.isASCII), let value = Int(digits) else { return nil }
            self.init(year: value / 10_000, month: value / 100 % 100, day: value % 100)
            guard (1...12).contains(month), (1...Self.daysIn(year, month)).contains(day) else { return nil }
        }

        static func < (a: Day, b: Day) -> Bool {
            (a.year, a.month, a.day) < (b.year, b.month, b.day)
        }

        var description: String { String(format: "%04d%02d%02d", year, month, day) }

        /// Days since 1970-01-01 (proleptic Gregorian).
        var ordinal: Int {
            let y = month <= 2 ? year - 1 : year
            let era = (y >= 0 ? y : y - 399) / 400
            let yoe = y - era * 400
            let mp = (month + 9) % 12
            let doy = (153 * mp + 2) / 5 + day - 1
            let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            return era * 146_097 + doe - 719_468
        }

        init(ordinal: Int) {
            let z = ordinal + 719_468
            let era = (z >= 0 ? z : z - 146_096) / 146_097
            let doe = z - era * 146_097
            let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
            let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
            let mp = (5 * doy + 2) / 153
            let d = doy - (153 * mp + 2) / 5 + 1
            let m = mp < 10 ? mp + 3 : mp - 9
            self.init(year: yoe + era * 400 + (m <= 2 ? 1 : 0), month: m, day: d)
        }

        func adding(days: Int) -> Day { Day(ordinal: ordinal + days) }

        /// 0 = Sunday … 6 = Saturday.
        var weekday: Int { ((ordinal % 7) + 7 + 4) % 7 }

        static func daysIn(_ year: Int, _ month: Int) -> Int {
            switch month {
            case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
            case 4, 6, 9, 11: return 30
            default: return 31
            }
        }

        /// This day at `clock` (hour, minute, second) on the wall clock of
        /// `zone`.
        func date(at clock: (Int, Int, Int), in zone: TimeZone) -> Date? {
            Self.calendar(zone).date(from: DateComponents(year: year, month: month, day: day, hour: clock.0,
                                                          minute: clock.1, second: clock.2))
        }

        static func calendar(_ zone: TimeZone) -> Calendar {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return calendar
        }
    }

    static let weekdayCodes = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]

    // MARK: - RRULE

    /// One `RRULE` line, its parts in their order. Only `FREQ`, `INTERVAL`,
    /// `COUNT`, `UNTIL`, `BYDAY`, `BYMONTHDAY`, `BYMONTH` and `WKST` are
    /// understood; any other part makes the rule `unsupported` for what
    /// needs to read it.
    struct Rule: Equatable, Sendable {
        var parts: [(key: String, value: String)]

        static func == (a: Rule, b: Rule) -> Bool { a.line == b.line }

        init?(_ line: String) {
            let upper = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard upper.uppercased().hasPrefix("RRULE:") else { return nil }
            var parts: [(key: String, value: String)] = []
            for piece in upper.dropFirst("RRULE:".count).split(separator: ";") where !piece.isEmpty {
                let pair = piece.split(separator: "=", maxSplits: 1).map(String.init)
                guard pair.count == 2, !pair[0].isEmpty, !pair[1].isEmpty else { return nil }
                parts.append((pair[0].uppercased(), pair[1]))
            }
            guard parts.contains(where: { $0.key == "FREQ" }) else { return nil }
            self.parts = parts
        }

        var line: String { "RRULE:" + parts.map { "\($0.key)=\($0.value)" }.joined(separator: ";") }

        subscript(key: String) -> String? {
            get { parts.first { $0.key == key }?.value }
            set {
                if let value = newValue {
                    if let i = parts.firstIndex(where: { $0.key == key }) { parts[i].value = value } else {
                        parts.append((key, value))
                    }
                } else {
                    parts.removeAll { $0.key == key }
                }
            }
        }

        static let known: Set<String> = ["FREQ", "INTERVAL", "COUNT", "UNTIL", "BYDAY", "BYMONTHDAY",
                                         "BYMONTH", "WKST"]
        static let frequencies: Set<String> = ["DAILY", "WEEKLY", "MONTHLY", "YEARLY"]

        var freq: String { (self["FREQ"] ?? "").uppercased() }
        var interval: Int { self["INTERVAL"].flatMap(Int.init).map { min(max($0, 1), Self.maxNumber) } ?? 1 }
        var count: Int? { self["COUNT"].flatMap(Int.init) }

        /// INTERVAL and COUNT past this are refused: the rule comes from
        /// whoever owns the series, and no arithmetic may overflow.
        static let maxNumber = 10_000

        /// Every part understood, and a daily or longer frequency.
        var supported: Bool {
            Self.frequencies.contains(freq) && parts.allSatisfy { Self.known.contains($0.key) }
                && byDay != nil && byMonthDay != nil && byMonth != nil
                && (self["INTERVAL"] == nil || (1...Self.maxNumber).contains(Int(self["INTERVAL"] ?? "") ?? 0))
                && (self["COUNT"] == nil || (1...Self.maxNumber).contains(count ?? 0))
        }

        /// Parts that make several events a day: never split here, where
        /// a day names an event.
        var subDaily: Bool { parts.contains { ["BYHOUR", "BYMINUTE", "BYSECOND"].contains($0.key) } }

        /// `BYDAY`: an optional ordinal (`2MO`, `-1FR`) and a weekday.
        var byDay: [(ordinal: Int?, weekday: Int)]? {
            guard let raw = self["BYDAY"] else { return [] }
            var out: [(ordinal: Int?, weekday: Int)] = []
            for item in raw.uppercased().split(separator: ",") {
                let code = String(item.suffix(2))
                guard let weekday = weekdayCodes.firstIndex(of: code) else { return nil }
                let prefix = String(item.dropLast(2))
                if prefix.isEmpty { out.append((nil, weekday)); continue }
                // The range first: `abs(Int.min)` traps, and the rule is someone else's.
                guard let n = Int(prefix), (-53...53).contains(n), n != 0 else { return nil }
                out.append((n, weekday))
            }
            return out
        }

        var byMonthDay: [Int]? { Self.numbers(self["BYMONTHDAY"], range: 1...31, negative: true) }
        var byMonth: [Int]? { Self.numbers(self["BYMONTH"], range: 1...12, negative: false) }

        var weekStart: Int { self["WKST"].flatMap { weekdayCodes.firstIndex(of: $0.uppercased()) } ?? 1 }

        private static func numbers(_ raw: String?, range: ClosedRange<Int>, negative: Bool) -> [Int]? {
            guard let raw else { return [] }
            var out: [Int] = []
            for item in raw.split(separator: ",") {
                guard let n = Int(item), n.magnitude <= UInt(range.upperBound), range.contains(abs(n)),
                      negative || n > 0 else { return nil }
                out.append(n)
            }
            return out
        }
    }

    // MARK: - Expansion

    /// The rule's occurrences from `start` (the series' first day, always
    /// an occurrence, as Google counts it), in order, while `keepGoing`
    /// says so; at most `limit` days are produced. Nil for a rule not
    /// `supported`. `UNTIL` and `COUNT` are not applied: callers bound it.
    static func expand(_ rule: Rule, start: Day, limit: Int = 5_000,
                       while keepGoing: (Day) -> Bool) -> [Day]? {
        guard rule.supported, let byDay = rule.byDay, let byMonthDay = rule.byMonthDay,
              let byMonth = rule.byMonth else { return nil }
        let interval = rule.interval
        var out: [Day] = [start]
        var periods = 0
        func emit(_ days: [Day]) -> Bool {
            for day in days.sorted() where day > start {
                guard out.count < limit, keepGoing(day) else { return false }
                out.append(day)
            }
            return true
        }
        guard keepGoing(start) else { return [] }
        // Periods with nothing in them (Feb 30) still count; the cap stops
        // a rule that never matches.
        let maxPeriods = 10_000
        switch rule.freq {
        case "DAILY":
            var day = start
            while periods < maxPeriods {
                periods += 1
                day = day.adding(days: interval)
                let ok = (byMonth.isEmpty || byMonth.contains(day.month))
                    && (byMonthDay.isEmpty || matchesMonthDay(day, byMonthDay))
                    && (byDay.isEmpty || byDay.contains { $0.weekday == day.weekday })
                if ok, !emit([day]) { break }
            }
        case "WEEKLY":
            let weekdays = byDay.isEmpty ? [start.weekday] : byDay.map(\.weekday)
            let offset = (start.weekday - rule.weekStart + 7) % 7
            var weekFirst = start.adding(days: -offset)
            while periods < maxPeriods {
                let days = (0..<7).map { weekFirst.adding(days: $0) }.filter {
                    weekdays.contains($0.weekday) && (byMonth.isEmpty || byMonth.contains($0.month))
                }
                if !emit(days) { break }
                periods += 1
                weekFirst = weekFirst.adding(days: 7 * interval)
            }
        case "MONTHLY":
            var year = start.year, month = start.month
            while periods < maxPeriods {
                if byMonth.isEmpty || byMonth.contains(month) {
                    if !emit(monthDays(year, month, byDay: byDay, byMonthDay: byMonthDay, startDay: start.day)) {
                        break
                    }
                }
                periods += 1
                month += interval
                year += (month - 1) / 12
                month = (month - 1) % 12 + 1
            }
        case "YEARLY":
            // BYDAY with an ordinal and no BYMONTH counts within the year:
            // not made by Google's editor, not expanded here.
            if byMonth.isEmpty, byDay.contains(where: { $0.ordinal != nil }) { return nil }
            if byMonth.isEmpty, !byDay.isEmpty, byMonthDay.isEmpty { return nil }
            var year = start.year
            let months = byMonth.isEmpty ? [start.month] : byMonth.sorted()
            while periods < maxPeriods {
                var days: [Day] = []
                for month in months {
                    days += monthDays(year, month, byDay: byDay, byMonthDay: byMonthDay, startDay: start.day)
                }
                if !emit(days) { break }
                periods += 1
                year += interval
            }
        default:
            return nil
        }
        return out
    }

    private static func matchesMonthDay(_ day: Day, _ byMonthDay: [Int]) -> Bool {
        let length = Day.daysIn(day.year, day.month)
        return byMonthDay.contains { $0 > 0 ? $0 == day.day : length + $0 + 1 == day.day }
    }

    /// The days of one month a MONTHLY (or YEARLY, per month) rule picks.
    private static func monthDays(_ year: Int, _ month: Int, byDay: [(ordinal: Int?, weekday: Int)],
                                  byMonthDay: [Int], startDay: Int) -> [Day] {
        let length = Day.daysIn(year, month)
        let all = (1...length).map { Day(year: year, month: month, day: $0) }
        var picked: [Day]
        if byDay.isEmpty {
            picked = byMonthDay.isEmpty ? all.filter { $0.day == startDay }
                : all.filter { matchesMonthDay($0, byMonthDay) }
        } else {
            picked = []
            for entry in byDay {
                let same = all.filter { $0.weekday == entry.weekday }
                if let n = entry.ordinal {
                    let index = n > 0 ? n - 1 : same.count + n
                    if same.indices.contains(index) { picked.append(same[index]) }
                } else {
                    picked += same
                }
            }
            if !byMonthDay.isEmpty { picked = picked.filter { matchesMonthDay($0, byMonthDay) } }
        }
        return Array(Set(picked)).sorted()
    }

    // MARK: - The split

    enum Problem: Error, Equatable {
        /// The chosen event is the series' first: "All events" instead.
        case firstOccurrence
        /// A rule this code does not read where it must (COUNT to
        /// recount, a day change to remap, RDATE, several rules).
        case unsupported
        /// The new day cannot be carried into the rule (several month days,
        /// a yearly date, …).
        case dayChange
    }

    /// The series as Google has it: its first start, its lines.
    struct Series: Sendable {
        var recurrence: [String]
        /// The first occurrence's day in the series' zone.
        var firstDay: Day
        var isAllDay: Bool
        /// Where the series' days are read (its `start.timeZone`, else the
        /// calendar's).
        var zone: TimeZone
    }

    /// The chosen instance, before any change.
    struct Split: Sendable {
        /// Its `originalStartTime`, which names it even if it was moved.
        var originalStart: Date
        /// Its original day in the series' zone.
        var originalDay: Day
        /// The day it is on now, if it was moved on its own: a new day is
        /// measured from here (an unchanged day moves no rule). Nil: the
        /// original day.
        var currentDay: Day? = nil
    }

    /// The new series' first event, as the user saved it.
    struct NewStart: Sendable {
        var day: Day
        /// Nil for an all-day series.
        var clock: (Int, Int, Int)?
        var zone: TimeZone
    }

    struct Plan: Equatable, Sendable {
        /// The original series' lines: its rule ended before the split.
        var old: [String]
        /// The new series' lines; nil for a delete.
        var new: [String]?
    }

    /// The lines of both series. `excluded`: original days, in the series'
    /// zone, of the instances deleted after the split (cancelled
    /// exceptions); with the series' own EXDATEs they are carried into the
    /// new series, so a deleted event does not come back.
    static func plan(_ series: Series, split: Split, new start: NewStart?,
                     excluded: [Day] = []) throws -> Plan {
        guard split.originalDay > series.firstDay else { throw Problem.firstOccurrence }
        let rules = series.recurrence.compactMap(Rule.init)
        let others = series.recurrence.filter { Rule($0) == nil }
        // One rule, no RDATE or EXRULE: what Google's editor makes.
        guard rules.count == 1, var rule = rules.first,
              others.allSatisfy({ $0.uppercased().hasPrefix("EXDATE") }) else { throw Problem.unsupported }
        guard Rule.frequencies.contains(rule.freq), !rule.subDaily else { throw Problem.unsupported }
        let original = rule

        // The old series ends before the instance, or before the new
        // series' start if that is earlier: never the same days twice.
        var cut = split.originalStart
        var cutDay = split.originalDay
        if let start {
            let newInstant = start.day.date(at: start.clock ?? (0, 0, 0), in: start.clock == nil ? series.zone
                                                                                    : start.zone)
            if let newInstant, newInstant < cut { cut = newInstant }
            cutDay = min(cutDay, Day(cut, in: series.zone), start.day)
            guard cutDay > series.firstDay else { throw Problem.dayChange }
        }
        rule["COUNT"] = nil
        rule["UNTIL"] = series.isAllDay ? cutDay.adding(days: -1).description : utc(cut.addingTimeInterval(-1))
        let old = [rule.line] + others
        guard let start else { return Plan(old: old, new: nil) }

        let shift = start.day.ordinal - (split.currentDay ?? split.originalDay).ordinal
        var next = try remap(original, shift: shift, to: start.day)
        if original["COUNT"] != nil {
            guard original.supported, let count = original.count,
                  let before = expand(original, start: series.firstDay, limit: count + 1,
                                      while: { $0 < cutDay }) else { throw Problem.unsupported }
            // The instance exists, so it is within COUNT.
            next["COUNT"] = String(max(count - before.count, 1))
        }
        if let until = original["UNTIL"] {
            guard let last = lastDay(until, series: series) else { throw Problem.unsupported }
            next["UNTIL"] = untilValue(last.adding(days: shift), new: start)
        }
        let exdates = (exdateDays(others, zone: series.zone) + excluded)
            .filter { $0 >= split.originalDay }
            .map { $0.adding(days: shift) }
        var lines = [next.line]
        if !exdates.isEmpty { lines.append(exdateLine(Array(Set(exdates)).sorted(), new: start)) }
        return Plan(old: old, new: lines)
    }

    /// The rule with its weekday or month day moved by `shift` days, for a
    /// new series whose first day is `day`. A rule whose days come from its
    /// start alone needs nothing.
    static func remap(_ rule: Rule, shift: Int, to day: Day) throws -> Rule {
        guard shift != 0 else { return rule }
        guard rule.supported, let byDay = rule.byDay, let byMonthDay = rule.byMonthDay,
              let byMonth = rule.byMonth else { throw Problem.unsupported }
        var next = rule
        switch rule.freq {
        case "DAILY":
            guard byDay.isEmpty, byMonthDay.isEmpty, byMonth.isEmpty else { throw Problem.dayChange }
        case "WEEKLY":
            guard byMonth.isEmpty, byMonthDay.isEmpty else { throw Problem.dayChange }
            if !byDay.isEmpty {
                guard byDay.allSatisfy({ $0.ordinal == nil }) else { throw Problem.dayChange }
                // Every weekday moves with the event (Monday and Wednesday,
                // one day later: Tuesday and Thursday).
                let moved = byDay.map { (($0.weekday + shift) % 7 + 7) % 7 }
                var seen = Set<Int>()
                next["BYDAY"] = moved.filter { seen.insert($0).inserted }.map { weekdayCodes[$0] }
                    .joined(separator: ",")
            }
        case "MONTHLY":
            guard byMonth.isEmpty else { throw Problem.dayChange }
            if byDay.isEmpty, byMonthDay.isEmpty { break }
            if byDay.isEmpty, byMonthDay.count == 1 {
                // The last day stays the last day; a day number moves.
                next["BYMONTHDAY"] = byMonthDay[0] < 0 && day.day == Day.daysIn(day.year, day.month)
                    ? "-1" : String(day.day)
            } else if byMonthDay.isEmpty, byDay.count == 1, let ordinal = byDay[0].ordinal {
                let length = Day.daysIn(day.year, day.month)
                let n = ordinal < 0 && day.day + 7 > length ? -1 : (day.day - 1) / 7 + 1
                next["BYDAY"] = "\(n)\(weekdayCodes[day.weekday])"
            } else {
                throw Problem.dayChange
            }
        case "YEARLY":
            guard byDay.isEmpty, byMonthDay.isEmpty, byMonth.isEmpty else { throw Problem.dayChange }
        default:
            throw Problem.unsupported
        }
        return next
    }

    /// The last day an `UNTIL` value allows, in the series' zone.
    private static func lastDay(_ until: String, series: Series) -> Day? {
        if let day = Day(until) { return day }
        guard let instant = parseUTC(until) else { return nil }
        return Day(instant, in: series.zone)
    }

    /// `UNTIL` for the new series: its form follows the new start (a DATE
    /// for all-day, UTC for timed), at the end of the last day so a new
    /// time of day never drops the last event.
    private static func untilValue(_ last: Day, new: NewStart) -> String {
        guard new.clock != nil, let end = last.date(at: (23, 59, 59), in: new.zone) else {
            return last.description
        }
        return utc(end)
    }

    private static func exdateLine(_ days: [Day], new: NewStart) -> String {
        guard let clock = new.clock else {
            return "EXDATE;VALUE=DATE:" + days.map(\.description).joined(separator: ",")
        }
        let time = String(format: "T%02d%02d%02d", clock.0, clock.1, clock.2)
        return "EXDATE;TZID=\(new.zone.identifier):" + days.map { $0.description + time }.joined(separator: ",")
    }

    /// The days the series' own EXDATE lines take out, in its zone.
    static func exdateDays(_ lines: [String], zone: TimeZone) -> [Day] {
        var out: [Day] = []
        for line in lines {
            guard let colon = line.lastIndex(of: ":") else { continue }
            for value in line[line.index(after: colon)...].split(separator: ",") {
                let text = String(value).trimmingCharacters(in: .whitespaces)
                if let day = Day(text) {
                    out.append(day)
                } else if text.hasSuffix("Z"), let instant = parseUTC(text) {
                    out.append(Day(instant, in: zone))
                } else if text.count == 15, let day = Day(String(text.prefix(8))) {
                    // A wall-clock time (`TZID=`): its day is written.
                    out.append(day)
                }
            }
        }
        return out
    }

    /// `yyyyMMdd'T'HHmmss'Z'`.
    static func utc(_ date: Date) -> String {
        let parts = Day.calendar(TimeZone(identifier: "UTC") ?? .current)
            .dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d%02d%02dT%02d%02d%02dZ", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
                      parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }

    static func parseUTC(_ text: String) -> Date? {
        guard text.count == 16, text.hasSuffix("Z"), let day = Day(String(text.prefix(8))),
              let hh = Int(text.dropFirst(9).prefix(2)), let mm = Int(text.dropFirst(11).prefix(2)),
              let ss = Int(text.dropFirst(13).prefix(2)) else { return nil }
        return day.date(at: (hh, mm, ss), in: TimeZone(identifier: "UTC") ?? .current)
    }
}
