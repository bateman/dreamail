import CoreGraphics
import Foundation

/// One event as the day grid draws it. Plain values: titles stay on screen,
/// never logged (DEC-113).
struct CalendarDayEvent: Identifiable, Equatable, Sendable {
    /// Unique across calendars: calendar id and event id.
    let id: String
    let title: String
    let start: Date
    /// Exclusive.
    let end: Date
    let isAllDay: Bool
    /// The calendar's colour, `#rrggbb`.
    let colorHex: String
    let calendarName: String
    /// Google's text colour for `colorHex`, when it gives one.
    var textHex: String? = nil
    /// The cached event behind it, for the popover and the drawing of the
    /// user's answer.
    var record: CalendarPanelEventRecord? = nil
}

extension CalendarDayEvent {
    /// A cached event as the grid draws it. A working-location event is a
    /// label in the all-day band, never a block in the hours (§10.1).
    init(_ record: CalendarPanelEventRecord, calendarName: String) {
        self.init(id: "\(record.accountId)/\(record.calendarId)/\(record.eventId)", title: record.title,
                  start: record.startAt, end: record.endAt,
                  isAllDay: record.isAllDay || record.eventType == "workingLocation",
                  colorHex: record.colorHex, calendarName: calendarName, textHex: record.textHex,
                  record: record)
    }
}

extension CalendarDayEvent {
    /// The same event drawn at another time: a drag under way, or a drop
    /// whose write has not ended (§10.6).
    func moved(to span: DateInterval) -> CalendarDayEvent {
        CalendarDayEvent(id: id, title: title, start: span.start, end: span.end, isAllDay: isAllDay,
                         colorHex: colorHex, calendarName: calendarName, textHex: textHex, record: record)
    }
}

/// Pure geometry of the panel's day view (§3.2 and §10.1 of
/// `docs/calendar-side-panel-analysis.md`): the hour rows of one day in the
/// display zone, where each event goes, and how overlapping events share
/// the width.
///
/// Times are calendar arithmetic in the display zone, never 24 × 3,600 s: a
/// day with a DST change has 23 or 25 hour rows, and a position is the time
/// elapsed since the day's midnight, so every hour row is equally tall.
enum CalendarDayLayout {
    /// One hour row.
    static let hourHeight: CGFloat = 48
    /// Shorter events are drawn this long, title only.
    static let minimumMinutes: Double = 30
    /// Rows of all-day events shown before "+N more".
    static let allDayRows = 3
    /// The hour a day other than today opens scrolled to.
    static let defaultScrollHour = 8

    /// Midnight to midnight of the day holding `date`.
    static func day(containing date: Date, calendar: Calendar) -> DateInterval {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return DateInterval(start: start, end: end)
    }

    /// The start of every hour row: 23, 24 or 25 of them.
    static func hourStarts(of day: DateInterval) -> [Date] {
        var marks: [Date] = []
        var instant = day.start
        while instant < day.end {
            marks.append(instant)
            instant = instant.addingTimeInterval(3_600)
        }
        return marks
    }

    /// The grid's full height for `day`.
    static func height(of day: DateInterval) -> CGFloat {
        CGFloat(day.duration / 3_600) * hourHeight
    }

    /// The vertical position of an instant, clamped to the day.
    static func offset(of instant: Date, in day: DateInterval) -> CGFloat {
        let seconds = min(max(instant.timeIntervalSince(day.start), 0), day.duration)
        return CGFloat(seconds / 3_600) * hourHeight
    }

    /// The hour row holding `instant` (for scrolling to it).
    static func hourIndex(of instant: Date, in day: DateInterval) -> Int {
        let rows = hourStarts(of: day).count
        let index = Int(instant.timeIntervalSince(day.start) / 3_600)
        return min(max(index, 0), max(rows - 1, 0))
    }

    /// The row a day opens scrolled to: an hour before now on today, else
    /// 8:00 (on a DST day, the row that shows 8 o'clock).
    static func initialScrollRow(day: DateInterval, now: Date, calendar: Calendar) -> Int {
        if day.contains(now) { return max(0, hourIndex(of: now, in: day) - 1) }
        let eight = calendar.date(bySettingHour: defaultScrollHour, minute: 0, second: 0,
                                  of: day.start) ?? day.start
        return hourIndex(of: eight, in: day)
    }

    /// The all-day events of `day`, longest first then by title: a multi-day
    /// one shows on every day it covers.
    static func allDayEvents(_ events: [CalendarDayEvent], on day: DateInterval) -> [CalendarDayEvent] {
        events.filter { $0.isAllDay && $0.start < day.end && $0.end > day.start }
            .sorted {
                let a = $0.end.timeIntervalSince($0.start), b = $1.end.timeIntervalSince($1.start)
                return a != b ? a > b : ($0.title, $0.id) < ($1.title, $1.id)
            }
    }

    /// Where a timed event is drawn. `column` of `columns` is its slot in
    /// its group of overlapping events; it spans `span` columns, widened
    /// into free columns to its right.
    struct Placed: Equatable {
        let event: CalendarDayEvent
        let top: CGFloat
        let height: CGFloat
        let column: Int
        let columns: Int
        let span: Int
        /// Shorter than `minimumMinutes`: title only.
        let isShort: Bool

        /// Leading edge and width as fractions of the grid's width.
        var x: CGFloat { CGFloat(column) / CGFloat(columns) }
        var width: CGFloat { CGFloat(span) / CGFloat(columns) }
    }

    /// The timed events of `day`, clipped to it and packed: events that
    /// overlap, directly or through others, form a group laid out in
    /// columns; each takes the first column free at its start, then widens
    /// into the free columns to its right. An event is as tall as at least
    /// `minimumMinutes`, and that drawn length is what counts for overlap.
    static func layout(_ events: [CalendarDayEvent], on day: DateInterval) -> [Placed] {
        struct Item {
            let event: CalendarDayEvent
            let start: Date
            let end: Date
            let drawnEnd: Date
        }
        let items: [Item] = events.compactMap { event in
            guard !event.isAllDay else { return nil }
            // Zero-length events count at their instant.
            guard event.start < day.end, event.end > day.start
                    || (event.start == event.end && event.start >= day.start) else { return nil }
            let start = max(event.start, day.start)
            let end = min(max(event.end, start), day.end)
            let drawnEnd = min(max(end, start.addingTimeInterval(minimumMinutes * 60)), day.end)
            return Item(event: event, start: start, end: end, drawnEnd: drawnEnd)
        }
        .sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.drawnEnd != $1.drawnEnd { return $0.drawnEnd > $1.drawnEnd }
            return $0.event.id < $1.event.id
        }

        var placed: [Placed] = []
        var group: [(item: Item, column: Int)] = []
        var columnEnds: [Date] = []
        var groupEnd = Date.distantPast

        func flush() {
            let count = columnEnds.count
            for (index, entry) in group.enumerated() {
                // Widen while the next column has nothing that overlaps.
                var span = 1
                while entry.column + span < count,
                      !group.enumerated().contains(where: { other in
                          other.offset != index && other.element.column == entry.column + span
                              && other.element.item.start < entry.item.drawnEnd
                              && entry.item.start < other.element.item.drawnEnd
                      }) {
                    span += 1
                }
                let item = entry.item
                placed.append(Placed(
                    event: item.event,
                    top: offset(of: item.start, in: day),
                    height: max(offset(of: item.drawnEnd, in: day) - offset(of: item.start, in: day), 1),
                    column: entry.column, columns: count, span: span,
                    isShort: item.end.timeIntervalSince(item.start) < minimumMinutes * 60))
            }
            group.removeAll()
            columnEnds.removeAll()
        }

        for item in items {
            if !group.isEmpty, item.start >= groupEnd { flush() }
            if let free = columnEnds.firstIndex(where: { $0 <= item.start }) {
                columnEnds[free] = item.drawnEnd
                group.append((item, free))
            } else {
                columnEnds.append(item.drawnEnd)
                group.append((item, columnEnds.count - 1))
            }
            groupEnd = group.count == 1 ? item.drawnEnd : max(groupEnd, item.drawnEnd)
        }
        if !group.isEmpty { flush() }
        return placed
    }

    /// The hour gutter's zone label, as Google Calendar writes it:
    /// "GMT+01", "GMT-05", "GMT+05:30", "GMT+00".
    static func zoneLabel(_ zone: TimeZone, at instant: Date) -> String {
        let seconds = zone.secondsFromGMT(for: instant)
        let sign = seconds < 0 ? "-" : "+"
        let minutes = abs(seconds) / 60
        let hours = String(format: "%02d", minutes / 60)
        return minutes % 60 == 0
            ? "GMT\(sign)\(hours)"
            : "GMT\(sign)\(hours):\(String(format: "%02d", minutes % 60))"
    }

    /// An hour row's label in the user's 12/24-hour style ("9 AM", "09:00").
    static func hourLabel(_ instant: Date, calendar: Calendar, locale: Locale = .current) -> String {
        formatter("j", calendar: calendar, locale: locale).string(from: instant)
    }

    /// The header's date: "Monday, 1 December" in the user's locale.
    static func dateLabel(_ day: DateInterval, calendar: Calendar, locale: Locale = .current) -> String {
        formatter("EEEEdMMMM", calendar: calendar, locale: locale).string(from: day.start)
    }

    /// One formatter per template, calendar, zone and locale: a grid draws
    /// 25 hour labels each time.
    private static let formatters = NSCache<NSString, DateFormatter>()

    private static func formatter(_ template: String, calendar: Calendar, locale: Locale) -> DateFormatter {
        let key = "\(template)|\(calendar.identifier)|\(calendar.timeZone.identifier)|\(locale.identifier)"
            as NSString
        if let cached = formatters.object(forKey: key) { return cached }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate(template)
        formatters.setObject(formatter, forKey: key)
        return formatter
    }
}
