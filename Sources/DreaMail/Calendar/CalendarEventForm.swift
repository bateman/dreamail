import Foundation

// The event editor's rules, kept out of the view so unit tests drive them:
// the right-click menu, the guest chips, the "Does not repeat" menu and the
// time menus, after Google Calendar's quick editor in Gmail on the web.

// MARK: - Right-click menu

/// One entry of an event's right-click menu, with its SF Symbol: the
/// popover's actions (`CalendarEventPopover`), as the app's other menus
/// (`ThreadRowMenu`) draw them.
enum CalendarEventMenuItem: Equatable {
    case open, edit, delete, removeFromCalendar, yes, no, maybe

    var title: String {
        switch self {
        case .open: return "Open"
        case .edit: return "Edit event"
        case .delete: return "Delete event"
        case .removeFromCalendar: return "Remove from calendar"
        case .yes: return "Yes"
        case .no: return "No"
        case .maybe: return "Maybe"
        }
    }

    /// The popover's own glyphs where it has the action.
    var symbol: String {
        switch self {
        case .open: return "arrow.up.forward.square"
        case .edit: return "pencil"
        case .delete, .removeFromCalendar: return "trash"
        case .yes: return "checkmark.circle"
        case .no: return "xmark.circle"
        case .maybe: return "questionmark.circle"
        }
    }

    /// The menu's groups: Open; edit and delete (not on a busy block);
    /// the answers for an invitation.
    static func groups(permissions: CalendarPanelPermissions?, busyOnly: Bool) -> [[CalendarEventMenuItem]] {
        guard let p = permissions, !busyOnly else { return [[.open]] }
        var groups: [[CalendarEventMenuItem]] = [[.open, .edit, p.deleteRemovesOwnCopyOnly ? .removeFromCalendar : .delete]]
        if p.isGuest { groups.append([.yes, .no, .maybe]) }
        return groups
    }

    func isEnabled(_ p: CalendarPanelPermissions?) -> Bool {
        switch self {
        case .open: return true
        case .edit: return p?.canEdit == true
        case .delete, .removeFromCalendar: return p?.delete == true
        case .yes, .no, .maybe: return p?.respond == true
        }
    }
}

// MARK: - Guests

/// The guests field's chips (`TokenAddressField`) and the draft's guest list.
enum CalendarGuestChips {
    /// The draft's guests: the chips, then what is still typed in the field
    /// (Save and expand take it along, as Gmail does), as bare
    /// lower-case addresses, each once. Text without an `@` is no guest.
    static func guests(chips: [String], typed: String = "") -> [String] {
        let all = TokenAddressEditing.commit(tokens: chips, draft: typed).tokens
        var seen = Set<String>()
        return all.map(TokenAddressEditing.addressKey).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The chips drawn as errors: not an address Google takes.
    static func invalid(_ guests: [String]) -> Set<String> {
        Set(guests.filter { !CalendarEventBody.isAddress($0) })
    }
}

// MARK: - Repeat

/// Google Calendar's "Does not repeat" menu for a new event, named after
/// the start: "Weekly on Friday", "Monthly on the first Friday"…
enum CalendarRepeat: String, CaseIterable, Equatable, Sendable {
    case never, daily, weekly, monthly, annually, weekdays

    /// The weekday's RFC 5545 code, Sunday first as `Calendar.weekday`.
    private static let codes = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
    private static let ordinals = ["first", "second", "third", "fourth"]

    /// Nth weekday of its month; a fifth one is the month's last (-1).
    private static func ordinal(_ start: Date, calendar: Calendar) -> Int {
        let n = (calendar.component(.day, from: start) - 1) / 7 + 1
        return n > 4 ? -1 : n
    }

    private static func weekdayName(_ start: Date, calendar: Calendar) -> String {
        let names = calendar.standaloneWeekdaySymbols
        return names[(calendar.component(.weekday, from: start) - 1) % names.count]
    }

    func title(start: Date, calendar: Calendar) -> String {
        switch self {
        case .never: return "Does not repeat"
        case .daily: return "Daily"
        case .weekly: return "Weekly on \(Self.weekdayName(start, calendar: calendar))"
        case .monthly:
            let n = Self.ordinal(start, calendar: calendar)
            let word = n < 0 ? "last" : Self.ordinals[n - 1]
            return "Monthly on the \(word) \(Self.weekdayName(start, calendar: calendar))"
        case .annually:
            var style = Date.FormatStyle(date: .omitted, time: .omitted).month(.wide).day()
            style.timeZone = calendar.timeZone
            style.locale = calendar.locale ?? .current
            return "Annually on \(start.formatted(style))"
        case .weekdays: return "Every weekday (Monday to Friday)"
        }
    }

    /// The `recurrence` line of the insert; nil for "Does not repeat".
    /// The weekday is the start's in `calendar` (the event's zone).
    func rule(start: Date, calendar: Calendar) -> String? {
        let day = Self.codes[(calendar.component(.weekday, from: start) - 1) % 7]
        switch self {
        case .never: return nil
        case .daily: return "RRULE:FREQ=DAILY"
        case .weekly: return "RRULE:FREQ=WEEKLY;BYDAY=\(day)"
        case .monthly: return "RRULE:FREQ=MONTHLY;BYDAY=\(Self.ordinal(start, calendar: calendar))\(day)"
        case .annually: return "RRULE:FREQ=YEARLY"
        case .weekdays: return "RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR"
        }
    }
}

/// The "Repeat" menu of an existing event (DEC-129): what it does now,
/// then the presets. A series says its rule in words
/// (`CalendarRecurrenceText`), "Custom…" when it cannot; a single event
/// says "Does not repeat". A preset that writes the series' own rule is not
/// listed twice, and "Does not repeat" is not offered for a series.
enum CalendarRepeatMenu {
    static let custom = "Custom…"
    /// The menu's tags past the presets' raw values: Gmail's "Custom…",
    /// which opens the dialog, and the rule made there, in words.
    static let customTag = "custom.open"
    static let customRuleTag = "custom.rule"

    /// The custom rule the draft holds, in words (DEC-132); nil without
    /// one. `calendar`: the editor's, in the event's zone.
    static func customTitle(_ draft: CalendarEventDraft, calendar: Calendar) -> String? {
        guard let line = draft.repeatRule(calendar: calendar), draft.custom != nil else { return nil }
        return CalendarRecurrenceText.describe([line], start: draft.start, zone: calendar.timeZone) ?? custom
    }

    static func currentTitle(series: Bool, recurrence: [String]?, start: Date, zone: TimeZone) -> String {
        guard series else { return CalendarRepeat.never.title(start: start, calendar: .current) }
        return recurrence.flatMap { CalendarRecurrenceText.describe($0, start: start, zone: zone) } ?? custom
    }

    static func presets(series: Bool, recurrence: [String]?, start: Date, calendar: Calendar) -> [CalendarRepeat] {
        let own = (recurrence ?? []).filter { $0.uppercased().hasPrefix("RRULE:") }
        return CalendarRepeat.allCases.filter { option in
            guard option != .never else { return false }
            guard series, own.count == 1, let rule = option.rule(start: start, calendar: calendar) else { return true }
            return rule.caseInsensitiveCompare(own[0].trimmingCharacters(in: .whitespacesAndNewlines))
                != .orderedSame
        }
    }
}

// MARK: - Time menus

enum CalendarTimeChoices {
    static let step: TimeInterval = 15 * 60

    /// Start times of `day`, every 15 minutes (Google Calendar's list).
    static func starts(on day: Date, calendar: Calendar) -> [Date] {
        let midnight = calendar.startOfDay(for: day)
        guard let next = calendar.date(byAdding: .day, value: 1, to: midnight) else { return [] }
        return stride(from: midnight.timeIntervalSinceReferenceDate, to: next.timeIntervalSinceReferenceDate,
                      by: step).map { Date(timeIntervalSinceReferenceDate: $0) }
    }

    /// End times after `start`, every 15 minutes, for the next 24 hours.
    static func ends(after start: Date) -> [Date] {
        (1...96).map { start.addingTimeInterval(TimeInterval($0) * step) }
    }

    /// The Mac's clock: 24 hours when its time format has no day period.
    static var macUses24Hour: Bool {
        !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a")
    }

    /// "08:00" on a 24-hour Mac (zero in front, as Gmail), "8:00 AM" on a
    /// 12-hour one, in the event's zone.
    static func clock(_ date: Date, calendar: Calendar, use24Hour: Bool) -> String {
        if use24Hour {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = calendar.timeZone
            f.dateFormat = "HH:mm"
            return f.string(from: date)
        }
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    /// The row a list opens on: the selected time, else the last row not
    /// after it, else the first. Nil for an empty list.
    static func scrollIndex(selected: Date, in rows: [Date]) -> Int? {
        if let exact = rows.firstIndex(of: selected) { return exact }
        return rows.isEmpty ? nil : (rows.lastIndex { $0 <= selected } ?? 0)
    }

    /// A typed time on `day`: "9", "910", "9:10", "9.10", "21:30", "9pm",
    /// "9:10 am". A bare number is a 24-hour clock; "am"/"pm" (or "a"/"p")
    /// makes it a 12-hour one. Nil when it is not a time.
    static func parse(_ text: String, on day: Date, calendar: Calendar) -> Date? {
        var body = text.lowercased().filter { !$0.isWhitespace }
        var period: Character?
        if body.hasSuffix("am") || body.hasSuffix("pm") { body.removeLast() }
        if let last = body.last, last == "a" || last == "p" { period = last; body.removeLast() }
        let parts = body.split(separator: ":", omittingEmptySubsequences: false).flatMap {
            $0.split(separator: ".", omittingEmptySubsequences: false)
        }
        guard body.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ":" || $0 == ".") }) else { return nil }
        let hm: (Int, Int)
        switch parts.count {
        case 1:
            let digits = String(parts[0])
            guard (1...4).contains(digits.count), let n = Int(digits) else { return nil }
            hm = digits.count <= 2 ? (n, 0) : (n / 100, n % 100)
        case 2:
            guard (1...2).contains(parts[0].count), parts[1].count == 2,
                  let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
            hm = (h, m)
        default:
            return nil
        }
        var hour = hm.0
        let minute = hm.1
        guard minute < 60 else { return nil }
        if let period {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (period == "p" ? 12 : 0)
        }
        guard hour < 24 else { return nil }
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
    }

    /// A typed end time: on the end's day, or the next one when that would
    /// not be after the start (as Gmail's list, which runs past midnight).
    static func parseEnd(_ text: String, start: Date, end: Date, calendar: Calendar) -> Date? {
        guard let same = parse(text, on: end, calendar: calendar) else { return nil }
        if same > start { return same }
        return calendar.date(byAdding: .day, value: 1, to: same)
    }

    /// "(15 mins)", "(1 hr)", "(1.5 hrs)", as Google Calendar's end list.
    static func length(from start: Date, to end: Date) -> String {
        let minutes = Int((end.timeIntervalSince(start) / 60).rounded())
        if minutes < 60 { return "(\(minutes) mins)" }
        let hours = Double(minutes) / 60
        let number = hours == hours.rounded() ? String(Int(hours)) : String(format: "%g", hours)
        return hours == 1 ? "(1 hr)" : "(\(number) hrs)"
    }
}

// MARK: - Time zone

enum CalendarZoneChoices {
    /// The zones by region ("Europe" → ["Europe/Rome", …]), for the time
    /// zone link's menu: Google's list is a long one too.
    /// Built once: the menu would otherwise group ~600 names on every
    /// keystroke in the editor.
    static let all = regions(TimeZone.knownTimeZoneIdentifiers)

    /// The "Event time zone" field's suggestions: zones whose name has the
    /// typed text ("new york", "Rome"), those starting with it first.
    static func matching(_ text: String, limit: Int = 8,
                         in identifiers: [String] = TimeZone.knownTimeZoneIdentifiers) -> [String] {
        let needle = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "_")
        guard !needle.isEmpty else { return [] }
        let hits = identifiers.filter { $0.lowercased().contains(needle) }
        func starts(_ id: String) -> Bool {
            id.lowercased().hasPrefix(needle) || id.lowercased().contains("/" + needle)
        }
        return Array((hits.filter(starts) + hits.filter { !starts($0) }).prefix(limit))
    }

    /// A zone Google takes: one of the system's identifiers.
    static func isZone(_ text: String, in identifiers: [String] = TimeZone.knownTimeZoneIdentifiers) -> Bool {
        identifiers.contains(text)
    }

    static func regions(_ identifiers: [String]) -> [(String, [String])] {
        let grouped = Dictionary(grouping: identifiers.filter { $0.contains("/") }) {
            String($0.prefix { $0 != "/" })
        }
        return grouped.keys.sorted().map { ($0, grouped[$0, default: []].sorted()) }
    }
}

// MARK: - Meeting link pasted in the place or description

/// A Zoom, Teams, Meet, Webex (or other known conferencing) link someone pasted into an event's place
/// or description, joined from a "Join with …" button as Gmail does for a
/// conference. Recognised with the invitation card's rules
/// (`CalendarMeetingLink`): plain `https` only, on the service's own domain
/// or a subdomain of it; a look-alike domain or any other link is no
/// meeting. Nothing is fetched.
enum CalendarPastedMeeting {
    struct Join: Equatable {
        let service: String
        let url: URL
    }

    /// Names for the services `CalendarMeetingLink.conferencingDomains`
    /// recognises; another one is named by its domain.
    static let names = [
        "zoom.us": "Zoom", "zoomgov.com": "Zoom", "teams.microsoft.com": "Microsoft Teams",
        "teams.live.com": "Microsoft Teams", "meet.google.com": "Google Meet", "webex.com": "Webex",
        "gotomeeting.com": "GoTo Meeting", "meet.goto.com": "GoTo Meeting", "whereby.com": "Whereby",
        "meet.jit.si": "Jitsi Meet", "chime.aws": "Amazon Chime", "bluejeans.com": "BlueJeans",
    ]

    /// The service's name for a conferencing link; nil for any other link.
    static func service(of link: String) -> String? {
        guard let host = URLComponents(string: link)?.host?.lowercased(),
              let domain = CalendarMeetingLink.conferencingDomains.first(where: {
                  host == $0 || host.hasSuffix("." + $0)
              }) else { return nil }
        return names[domain] ?? domain
    }

    /// The first meeting link in the place, else in the description.
    static func find(location: String, details: String) -> Join? {
        guard let link = CalendarMeetingLink.firstURL(in: location, where: CalendarMeetingLink.isConferencing)
                ?? CalendarMeetingLink.firstURL(in: details, where: CalendarMeetingLink.isConferencing),
              let url = URL(string: link), let name = service(of: link) else { return nil }
        return Join(service: name, url: url)
    }
}
