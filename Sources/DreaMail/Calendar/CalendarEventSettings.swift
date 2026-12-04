import Foundation

// An event's Busy / Free, visibility and notifications, as Google
// Calendar's editor in Gmail on the web sets them (DEC-131): `transparency`,
// `visibility` and `reminders` of the Calendar API. None of them is news
// to guests: changing one never asks to send updates. Foundation only.

/// Google Calendar's "Default visibility" menu. Google's "confidential"
/// reads as Private, as Google's own editor shows it, and is left as it is
/// unless the user picks another.
enum CalendarVisibility: String, CaseIterable, Equatable, Sendable {
    case `default`, `public`, `private`

    init(google: String?) {
        switch google {
        case "public": self = .public
        case "private", "confidential": self = .private
        default: self = .default
        }
    }

    var title: String {
        switch self {
        case .default: return "Default visibility"
        case .public: return "Public"
        case .private: return "Private"
        }
    }

    /// The "?" next to the menu: Google's help on event visibility, in
    /// short.
    static let help = """
        Default visibility: the event follows its calendar's sharing settings.
        Public: anyone who can see the calendar sees the event's details.
        Private: only people who can change events on the calendar see the details; \
        everyone else sees the time as busy.
        """
}

/// One notification: a popup ("Notification") or an e-mail, `minutes`
/// before the event's start.
struct CalendarReminder: Codable, Equatable, Hashable, Sendable {
    var method: String
    var minutes: Int

    static let popup = "popup"
    static let email = "email"
    /// Google's limits: four weeks before, five notifications.
    static let maxMinutes = 40_320
    static let maxCount = 5
    /// "Add notification": a popup half an hour before, as Google's.
    static let added = CalendarReminder(method: popup, minutes: 30)

    /// The menu's unit and the count in it: the largest unit that divides
    /// the minutes, as Google shows "1 hour" for 60 and "2 days" for 2880.
    var unit: CalendarReminderUnit {
        CalendarReminderUnit.allCases.reversed().first { minutes > 0 && minutes % $0.rawValue == 0 } ?? .minutes
    }

    var count: Int { minutes / unit.rawValue }

    /// "30 minutes before", "1 hour before", "2 days before, by email".
    var text: String {
        "\(count) \(count == 1 ? unit.singular : unit.plural) before" + (method == Self.email ? ", by email" : "")
    }

    /// A typed count: never negative, and bounded before the product so a
    /// huge number cannot overflow; past four weeks it is `problem`.
    func with(count: Int, unit: CalendarReminderUnit) -> CalendarReminder {
        CalendarReminder(method: method, minutes: min(max(count, 0), Self.maxMinutes + 1) * unit.rawValue)
    }

    /// Google's entry, or nil for one this code does not write back as it
    /// came (an unknown method, a time out of range).
    init?(google: GEventReminder) {
        guard let method = google.method, [Self.popup, Self.email].contains(method),
              let minutes = google.minutes, (0...Self.maxMinutes).contains(minutes) else { return nil }
        self.init(method: method, minutes: minutes)
    }

    init(method: String, minutes: Int) {
        self.method = method
        self.minutes = minutes
    }
}

enum CalendarReminderUnit: Int, CaseIterable, Sendable {
    case minutes = 1, hours = 60, days = 1_440, weeks = 10_080

    var singular: String {
        switch self {
        case .minutes: return "minute"
        case .hours: return "hour"
        case .days: return "day"
        case .weeks: return "week"
        }
    }

    var plural: String { singular + "s" }
}

/// An event's notifications: the calendar's own (`useDefault`, Google's
/// default for a new event) or the event's list.
struct CalendarReminders: Codable, Equatable, Sendable {
    var useDefault: Bool
    var overrides: [CalendarReminder]

    static let calendarDefault = CalendarReminders(useDefault: true, overrides: [])
    /// Notifications not read as Google has them (`remindersLossy`): the
    /// editor shows this instead of the rows, and a save refuses to change
    /// them.
    static let lossyMessage = "Notifications can only be changed in Google Calendar."

    /// Google's `reminders`; none means the calendar's, as Google reads it.
    /// Entries this code cannot write back as they came make the list
    /// unreadable (nil): the editor then leaves it alone.
    init?(google: GEventReminders?) {
        guard let google, google.useDefault == false else {
            self = .calendarDefault
            return
        }
        let list = google.overrides ?? []
        let read = list.compactMap(CalendarReminder.init(google:))
        guard read.count == list.count, read.count <= CalendarReminder.maxCount else { return nil }
        self.init(useDefault: false, overrides: read)
    }

    init(useDefault: Bool, overrides: [CalendarReminder]) {
        self.useDefault = useDefault
        self.overrides = overrides
    }

    /// The rows the editor shows: the calendar's when the event uses them.
    func shown(defaults: [CalendarReminder]) -> [CalendarReminder] {
        useDefault ? defaults : overrides
    }

    /// The event's own list from now on, as the user edited the rows.
    static func edited(_ rows: [CalendarReminder]) -> CalendarReminders {
        CalendarReminders(useDefault: false, overrides: rows)
    }

    /// Google's `reminders` body.
    var body: [String: Any] {
        if useDefault { return ["useDefault": true] }
        return ["useDefault": false,
                "overrides": overrides.map { ["method": $0.method, "minutes": $0.minutes] as [String: Any] }]
    }

    /// What Google would refuse: more than five, or one out of range.
    var problem: String? {
        guard !useDefault else { return nil }
        if overrides.count > CalendarReminder.maxCount {
            return "An event can have at most \(CalendarReminder.maxCount) notifications."
        }
        if overrides.contains(where: { !(0...CalendarReminder.maxMinutes).contains($0.minutes) }) {
            return "A notification can be at most 4 weeks before the event."
        }
        return nil
    }

    /// The cache's column: JSON, nil for the calendar's own.
    var cached: String? {
        useDefault ? nil : (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// The cache's column read back; nil (the calendar's) when absent.
    static func fromCache(_ text: String?) -> CalendarReminders {
        text.flatMap { try? JSONDecoder().decode(CalendarReminders.self, from: Data($0.utf8)) } ?? .calendarDefault
    }

    /// A calendar's `defaultReminders` as the cache keeps them (JSON), at
    /// most five readable ones; nil when Google sent none (not known).
    static func cachedDefaults(_ google: [GEventReminder]?) -> String? {
        guard let google else { return nil }
        let read = google.compactMap(CalendarReminder.init(google:)).prefix(CalendarReminder.maxCount)
        return (try? JSONEncoder().encode(Array(read))).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Nil when the calendar's own are not known (the list not read yet,
    /// or no calendar list grant): the editor then does not show them as
    /// none.
    static func defaults(fromCache text: String?) -> [CalendarReminder]? {
        text.flatMap { try? JSONDecoder().decode([CalendarReminder].self, from: Data($0.utf8)) }
    }
}
