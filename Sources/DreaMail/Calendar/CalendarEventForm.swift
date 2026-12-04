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
    /// (Save and "More options" take it along, as Gmail does), as bare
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

    static func regions(_ identifiers: [String]) -> [(String, [String])] {
        let grouped = Dictionary(grouping: identifiers.filter { $0.contains("/") }) {
            String($0.prefix { $0 != "/" })
        }
        return grouped.keys.sorted().map { ($0, grouped[$0, default: []].sorted()) }
    }
}

extension CalendarZoneChoices {
    /// A timed event moved to another zone as Google Calendar does: its
    /// start and end keep their clock time and date, now in `id`. An
    /// all-day event only takes the zone (it has no time).
    static func moving(_ draft: CalendarEventDraft, to id: String,
                       fallback: TimeZone = .current) -> CalendarEventDraft {
        var moved = draft
        moved.timeZone = id
        guard !draft.isAllDay, let target = TimeZone(identifier: id) else { return moved }
        let source = TimeZone(identifier: draft.timeZone) ?? fallback
        moved.start = CalendarEventDraft.sameClock(draft.start, from: source, to: target)
        moved.end = CalendarEventDraft.sameClock(draft.end, from: source, to: target)
        return moved
    }
}

extension CalendarEventDraft {
    /// The same date and clock time as `date` in `from`, read in `to`.
    static func sameClock(_ date: Date, from: TimeZone, to: TimeZone) -> Date {
        var source = Calendar(identifier: .gregorian)
        source.timeZone = from
        var target = Calendar(identifier: .gregorian)
        target.timeZone = to
        let parts = source.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return target.date(from: parts) ?? date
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
