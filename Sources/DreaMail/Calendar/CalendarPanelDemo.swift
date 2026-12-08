import Foundation
import GRDB
import Security

/// Fictional calendars for the demo inbox (`DREAMAIL_DEMO=1`), served by a
/// fake transport behind the real `CalendarIntegration`, `CalendarClient`
/// and panel cache, so the whole read path (calendar list, colours, window,
/// busy blocks, picker, unified and single views) runs with nothing leaving
/// the Mac. The cache is an in-memory database of its own: the demo never
/// touches the app's database, the Keychain or the network. `example.com`
/// names only.
enum CalendarPanelDemo {
    struct DemoCalendar: Sendable {
        let account: String
        let id: String
        let name: String
        let colorHex: String
        let role: String
        var primary = false
        var selected = true
    }

    static let you = DemoSeed.account
    /// The demo's one series: the daily stand-up on the user's calendar.
    static let standupSeries = "standup"
    /// The stand-up began this many days before today.
    static let standupAge = 14
    static let zoe = DemoSeed.secondAccount

    /// Google Calendar's default palette ("Peacock", "Sage", "Tangerine",
    /// "Grape", "Graphite"). The team calendar is seen by both accounts:
    /// shown once in the unified view, under Zoe's (writer beats reader).
    static let calendars = [
        DemoCalendar(account: you, id: you, name: "You", colorHex: "#039be5", role: "owner", primary: true),
        DemoCalendar(account: you, id: "team@example.com", name: "Team", colorHex: "#33b679", role: "reader"),
        DemoCalendar(account: you, id: "holidays@example.com", name: "Holidays", colorHex: "#f4511e",
                     role: "reader"),
        DemoCalendar(account: you, id: "side@example.com", name: "Side project", colorHex: "#616161",
                     role: "owner", selected: false),
        DemoCalendar(account: zoe, id: zoe, name: "Zoe", colorHex: "#8e24aa", role: "owner", primary: true),
        DemoCalendar(account: zoe, id: "team@example.com", name: "Team", colorHex: "#33b679", role: "writer"),
        DemoCalendar(account: zoe, id: "room@example.com", name: "Room A", colorHex: "#9e9e9e",
                     role: "freeBusyReader"),
    ]

    /// Two entries of Google's event palette: "Tomato" and "Banana".
    static let eventPalette = ["11": ("#d50000", "#ffffff"), "5": ("#f6bf26", "#1d1d1d")]

    /// The demo's own integration, over an in-memory copy of the schema.
    @MainActor static let integration: CalendarIntegration = makeIntegration()

    /// `observe`: sees each request first (tests count the writes).
    @MainActor static func makeIntegration(zone: TimeZone = .current,
                                           observe: (@Sendable (URLRequest) -> Void)? = nil) -> CalendarIntegration {
        // In memory, demo only. Should it fail, the demo panel is off: an
        // integration that is not enabled never opens its database.
        let queue = try? demoDatabase()
        let deps = CalendarIntegration.Dependencies(
            enabled: queue != nil,
            database: {
                if let queue { return queue }
                return AppDatabase.shared.dbPool
            },
            steps: CalendarAuthorization.Steps(
                authorize: { _, _ in throw CalendarError.switchedOff },
                signedInEmail: { _ in throw CalendarError.switchedOff },
                saveRefreshToken: { _, _ in throw CalendarError.switchedOff }),
            transport: observe.map { observe in
                let base = transport(zone: zone)
                return CalendarTransport { observe($0); return try await base.data($0) }
            } ?? transport(zone: zone),
            // The "token" names the account, so the fake transport knows
            // whose calendars to answer with. No Keychain, no refresh.
            readRefreshToken: { key in
                .value(String(key.dropFirst("calendarRefreshToken.".count)))
            },
            refresh: { account in ("demo:\(account)", 3_600) },
            deleteRefreshToken: { _ in errSecSuccess })
        return CalendarIntegration(dependencies: deps)
    }

    /// The schema in memory, with both demo accounts connected.
    private static func demoDatabase() throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue)
        try queue.write { db in
            for account in [you, zoe] {
                try Account(id: account, displayName: account, historyId: nil, lastSyncAt: nil,
                            senderName: "").insert(db)
                try CalendarStore.saveGrant(db, accountId: account,
                                            scopes: CalendarScope.recommended.joined(separator: " "),
                                            at: Date())
            }
        }
        return queue
    }

    /// Answers calendarList, colors, events and freeBusy from fixed data,
    /// and the panel's writes (PR 3) into `writes`, in memory for the
    /// app's run; anything else is a 404. Never touches the network.
    static func transport(zone: TimeZone) -> CalendarTransport {
        CalendarTransport { request in
            guard let url = request.url,
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw CalendarError.badResponse
            }
            let account = (request.value(forHTTPHeaderField: "Authorization") ?? "")
                .replacingOccurrences(of: "Bearer demo:", with: "")
            let path = components.percentEncodedPath
            let query = Dictionary(
                (components.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                uniquingKeysWith: { first, _ in first })
            let body: Data
            if let write = writeReply(request, path: path, query: query, zone: zone) {
                return try reply(url, status: write.status, body: write.body)
            }
            if path.hasSuffix("/users/me/calendarList") {
                body = calendarListJSON(account: account)
            } else if path.hasSuffix("/colors") {
                body = colorsJSON()
            } else if path.hasSuffix("/freeBusy"), request.httpMethod == "POST" {
                body = freeBusyJSON(request.httpBody, zone: zone)
            } else if let calendar = calendars.first(where: {
                $0.account == account && $0.role != "freeBusyReader"
                    && path.hasSuffix("/calendars/\(CalendarClient.pathSegment($0.id))/events")
            }), let min = query["timeMin"].flatMap(CalendarClient.parseDateTime),
                      let max = query["timeMax"].flatMap(CalendarClient.parseDateTime) {
                body = eventsJSON(calendarId: calendar.id, from: min, to: max, zone: zone)
            } else {
                return try reply(url, status: 404, body: Data())
            }
            return try reply(url, status: 200, body: body)
        }
    }

    private static func reply(_ url: URL, status: Int, body: Data) throws -> (Data, URLResponse) {
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else {
            throw CalendarError.badResponse
        }
        return (body, response)
    }

    private static func calendarListJSON(account: String) -> Data {
        let items: [[String: Any]] = calendars.filter { $0.account == account }.map { c -> [String: Any] in
            var entry: [String: Any] = ["id": c.id, "summary": c.name, "primary": c.primary, "accessRole": c.role,
                                        "backgroundColor": c.colorHex, "foregroundColor": "#ffffff",
                                        "selected": c.selected]
            // Google's default for a calendar one can write to: a popup
            // half an hour before (DEC-131).
            if ["owner", "writer"].contains(c.role) {
                entry["defaultReminders"] = [["method": "popup", "minutes": 30]]
            }
            return entry
        }
        return (try? JSONSerialization.data(withJSONObject: ["items": items])) ?? Data()
    }

    private static func colorsJSON() -> Data {
        let event = eventPalette.mapValues { ["background": $0.0, "foreground": $0.1] }
        return (try? JSONSerialization.data(withJSONObject: ["calendar": [String: Any](), "event": event] as [String: Any]))
            ?? Data()
    }

    private static func dayStarts(from min: Date, to max: Date, zone: TimeZone) -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var day = calendar.startOfDay(for: min)
        var days: [Date] = []
        while day < max, days.count < 400 {
            days.append(day)
            day = calendar.date(byAdding: .day, value: 1, to: day) ?? max
        }
        return days
    }

    /// The room is busy 13:00–14:00 every day.
    private static func freeBusyJSON(_ body: Data?, zone: TimeZone) -> Data {
        guard let body, let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let min = (object["timeMin"] as? String).flatMap(CalendarClient.parseDateTime),
              let max = (object["timeMax"] as? String).flatMap(CalendarClient.parseDateTime),
              let items = object["items"] as? [[String: Any]] else { return Data() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let busy = dayStarts(from: min, to: max, zone: zone).compactMap { day -> [String: String]? in
            guard let start = calendar.date(bySettingHour: 13, minute: 0, second: 0, of: day),
                  let end = calendar.date(bySettingHour: 14, minute: 0, second: 0, of: day) else { return nil }
            return ["start": CalendarClient.rfc3339(start), "end": CalendarClient.rfc3339(end)]
        }
        var result: [String: Any] = [:]
        for item in items {
            guard let id = item["id"] as? String else { continue }
            result[id] = ["busy": busy]
        }
        return (try? JSONSerialization.data(withJSONObject: ["calendars": result])) ?? Data()
    }

    /// The same fictional day on every day of the window: overlaps (three
    /// at once at 10:00, a pair at 15:00), a short event, an evening event
    /// crossing midnight, all-day events, every answer (accepted, declined,
    /// tentative, not answered), an event colour, a Meet and a Zoom link.
    private static func eventsJSON(calendarId: String, from min: Date, to max: Date,
                                   zone: TimeZone) -> Data {
        let list: [String: Any] = ["items": eventItems(calendarId: calendarId, from: min, to: max, zone: zone),
                                   "timeZone": zone.identifier]
        return (try? JSONSerialization.data(withJSONObject: list)) ?? Data()
    }

    private static func eventItems(calendarId: String, from min: Date, to max: Date,
                                   zone: TimeZone) -> [[String: Any]] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var items: [[String: Any]] = []
        for midnight in dayStarts(from: min, to: max, zone: zone) {
            items += dayItems(calendarId: calendarId, midnight: midnight, calendar: calendar)
        }
        return writes.applied(to: items, calendarId: calendarId, from: min, to: max, zone: zone)
            .filter { overlaps($0, min: min, max: max, zone: zone) }
    }

    /// events.instances of a series (PR 5): its instances in the window,
    /// and with `showDeleted` the stand-up's deleted ones as cancelled.
    private static func instancesJSON(calendarId: String, seriesId: String, query: [String: String],
                                      zone: TimeZone) -> Data? {
        guard let min = query["timeMin"].flatMap(CalendarClient.parseDateTime),
              let max = query["timeMax"].flatMap(CalendarClient.parseDateTime) else { return nil }
        var items = eventItems(calendarId: calendarId, from: min, to: max, zone: zone)
            .filter { $0["recurringEventId"] as? String == seriesId }
        if query["showDeleted"] == "true", seriesId == standupSeries {
            items += writes.deletedIds(calendarId: calendarId, prefix: standupSeries).compactMap { id in
                guard var item = generated(calendarId: calendarId, eventId: id, zone: zone) else { return nil }
                item["status"] = "cancelled"
                return item
            }
        }
        return try? JSONSerialization.data(withJSONObject: ["items": items])
    }

    private static func dayItems(calendarId: String, midnight: Date, calendar: Calendar) -> [[String: Any]] {
        func at(_ hour: Int, _ minute: Int = 0, dayOffset: Int = 0) -> String {
            let day = calendar.date(byAdding: .day, value: dayOffset, to: midnight) ?? midnight
            let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
            return CalendarClient.rfc3339(date)
        }
        func day(_ offset: Int) -> String {
            let date = calendar.date(byAdding: .day, value: offset, to: midnight) ?? midnight
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }
        let suffix = day(0).replacingOccurrences(of: "-", with: "")
        let link = "https://www.google.com/calendar/event?eid=demo\(suffix)"
        func timed(_ id: String, _ title: String, _ start: String, _ end: String,
                   _ extra: [String: Any] = [:]) -> [String: Any] {
            let base: [String: Any] = [
                "id": "\(id)\(suffix)", "status": "confirmed", "summary": title, "htmlLink": link,
                "etag": "\"1\"", "organizer": ["email": calendarId, "self": true] as [String: Any],
                "start": ["dateTime": start], "end": ["dateTime": end]]
            return base.merging(extra) { _, new in new }
        }
        func allDay(_ id: String, _ title: String, _ from: Int, _ to: Int) -> [String: Any] {
            ["id": "\(id)\(suffix)", "status": "confirmed", "summary": title, "htmlLink": link,
             "etag": "\"1\"", "organizer": ["email": calendarId, "self": true] as [String: Any],
             "start": ["date": day(from)], "end": ["date": day(to)]]
        }
        func guests(_ me: String, _ others: [(String, String)], organizer: String) -> [[String: Any]] {
            let first: [String: Any] = ["email": organizer, "organizer": true, "responseStatus": "accepted"]
            let mine: [String: Any] = ["email": you, "self": true, "responseStatus": me]
            return [first] + others.map { ["email": $0.0, "responseStatus": $0.1] as [String: Any] } + [mine]
        }
        switch calendarId {
        case you:
            return [
                timed(standupSeries, "Daily stand-up", at(9), at(9, 15), [
                    "recurringEventId": standupSeries,
                    "originalStartTime": ["dateTime": at(9)],
                    "organizer": ["email": you, "self": true] as [String: Any]]),
                timed("review", "Design review", at(10), at(11, 30), [
                    "location": "Room 2, example.com HQ",
                    "colorId": "11",
                    "hangoutLink": "https://meet.google.com/abc-defg-hij",
                    "description": "Agenda: <b>mock-ups</b><br>Notes: "
                        + "<a href=\"https://docs.example.com/review\">the review doc</a>",
                    "organizer": ["email": "alex@example.com", "displayName": "Alex Doe"],
                    "attendees": guests("needsAction", [("sam@example.com", "accepted"),
                                                        ("kim@example.com", "tentative"),
                                                        ("lee@example.com", "declined")],
                                        organizer: "alex@example.com")]),
                timed("focus", "Focus time", at(14), at(16), ["eventType": "focusTime"]),
                timed("dinner", "Dinner with Alex", at(20), at(0, 30, dayOffset: 1), [
                    "organizer": ["email": "alex@example.com"],
                    "attendees": guests("declined", [], organizer: "alex@example.com")]),
                allDay("trip", "Trip to Lisbon", 0, 1),
            ]
        case "team@example.com":
            return [
                timed("sync", "Team sync", at(10), at(11), [
                    "colorId": "5",
                    "organizer": ["email": "team@example.com"],
                    "attendees": guests("tentative", [("sam@example.com", "accepted")],
                                        organizer: "kim@example.com")]),
                timed("lunch", "Lunch & learn", at(10, 30), at(12)),
                timed("retro", "Sprint retro", at(15), at(16), [
                    "conferenceData": ["entryPoints": [
                        ["entryPointType": "video", "uri": "https://zoom.example.com/j/123",
                         "label": "zoom.example.com/j/123"],
                        ["entryPointType": "phone", "uri": "tel:+1-555-0100",
                         "label": "+1 555 0100"]]]]),
                allDay("offsite", "Team offsite planning", 0, 1),
            ]
        case "holidays@example.com":
            return [allDay("holiday", "Example Day", 0, 1)]
        case "side@example.com":
            return [timed("side", "Side project", at(18), at(19))]
        case zoe:
            return [timed("oneone", "1:1 with Zoe", at(11, 30), at(12))]
        default:
            return []
        }
    }

    // MARK: Writes (PR 3)

    /// The demo's writes for this run of the app: created events, edits
    /// (whole items) and deletions, answers (a patch of the attendees), and
    /// a series' master (PR 4): its edits reach every instance not changed
    /// on its own, its deletion takes them all. Memory only; never the
    /// network.
    static let writes = DemoWrites()

    final class DemoWrites: @unchecked Sendable {
        private let lock = NSLock()
        private var created: [String: [[String: Any]]] = [:]
        private var edited: [String: [String: Any]] = [:]
        private var deleted: Set<String> = []
        private var counter = 0

        private func key(_ calendarId: String, _ eventId: String) -> String { calendarId + "\n" + eventId }

        /// The generated day with edits and deletions applied, plus the
        /// events created on the calendar (a created series as its
        /// instances from `min` to `max`, PR 5).
        func applied(to items: [[String: Any]], calendarId: String, from min: Date, to max: Date,
                     zone: TimeZone) -> [[String: Any]] {
            lock.withLock {
                let made = (created[calendarId] ?? []).flatMap { item -> [[String: Any]] in
                    guard item["recurrence"] != nil else { return [item] }
                    return instances(of: item, calendarId: calendarId, from: min, to: max, zone: zone)
                }
                return items.compactMap { item -> [String: Any]? in
                    guard let id = item["id"] as? String, !deleted.contains(key(calendarId, id)),
                          !seriesDeleted(item, calendarId: calendarId) else { return nil }
                    if let mine = edited[key(calendarId, id)] {
                        let series = (item["recurringEventId"] as? String).flatMap { edited[key(calendarId, $0)] }
                        return Self.beyondEnd(mine, master: series) ? nil : mine
                    }
                    return seriesApplied(item, calendarId: calendarId, zone: zone)
                } + made
            }
        }

        /// The ids of the deleted events whose id starts with `prefix`.
        func deletedIds(calendarId: String, prefix: String) -> [String] {
            lock.withLock {
                deleted.compactMap { entry -> String? in
                    let parts = entry.components(separatedBy: "\n")
                    guard parts.count == 2, parts[0] == calendarId, parts[1].hasPrefix(prefix),
                          parts[1] != prefix else { return nil }
                    return parts[1]
                }
            }
        }

        /// One instance of a created series by its id (`<series>_<yyyyMMdd>`),
        /// as Google names them; nil for any other id.
        func createdInstance(calendarId: String, eventId: String, zone: TimeZone) -> [String: Any]? {
            let pieces = eventId.components(separatedBy: "_")
            guard pieces.count == 2, let day = CalendarRecurrenceSplit.Day(pieces[1]),
                  let midnight = day.date(at: (0, 0, 0), in: zone) else { return nil }
            return lock.withLock {
                guard let series = created[calendarId]?.first(where: { $0["id"] as? String == pieces[0] }),
                      series["recurrence"] != nil else { return nil }
                return instances(of: series, calendarId: calendarId, from: midnight,
                                 to: midnight.addingTimeInterval(86_400), zone: zone)
                    .first { $0["id"] as? String == eventId }
            }
        }

        /// A created series' instances that start from `min` to `max`, each
        /// at the series' wall-clock time, its own edits and deletion
        /// applied. Called under the lock.
        private func instances(of series: [String: Any], calendarId: String, from min: Date, to max: Date,
                               zone: TimeZone) -> [[String: Any]] {
            guard let id = series["id"] as? String,
                  let lines = series["recurrence"] as? [String],
                  let rule = lines.lazy.compactMap(CalendarRecurrenceSplit.Rule.init).first,
                  let start = series["start"] as? [String: Any], let end = series["end"] as? [String: Any]
            else { return [] }
            let allDay = start["date"] != nil
            let calendar = CalendarRecurrenceSplit.Day.calendar(zone)
            func instant(_ field: [String: Any]) -> Date? {
                if let date = field["date"] as? String {
                    return CalendarRecurrenceSplit.Day(date)?.date(at: (0, 0, 0), in: zone)
                }
                return (field["dateTime"] as? String).flatMap(CalendarClient.parseDateTime)
            }
            guard let first = instant(start), let last = instant(end) else { return [] }
            let firstDay = CalendarRecurrenceSplit.Day(first, in: zone)
            let lastDay = CalendarRecurrenceSplit.Day(max, in: zone)
            let excluded = Set(CalendarRecurrenceSplit.exdateDays(lines, zone: zone))
            let until = rule["UNTIL"].flatMap { value -> CalendarRecurrenceSplit.Day? in
                CalendarRecurrenceSplit.Day(value)
                    ?? CalendarRecurrenceSplit.parseUTC(value).map { CalendarRecurrenceSplit.Day($0, in: zone) }
            }
            let days = CalendarRecurrenceSplit.expand(rule, start: firstDay, limit: rule.count ?? 5_000) { day in
                day <= lastDay && (until.map { day <= $0 } ?? true)
            } ?? []
            let clock = calendar.dateComponents([.hour, .minute, .second], from: first)
            return days.compactMap { day -> [String: Any]? in
                guard !excluded.contains(day) else { return nil }
                let instanceId = "\(id)_\(day)"
                guard !deleted.contains(key(calendarId, instanceId)) else { return nil }
                if let mine = edited[key(calendarId, instanceId)] { return mine }
                guard let from = day.date(at: (clock.hour ?? 0, clock.minute ?? 0, clock.second ?? 0), in: zone),
                      from.addingTimeInterval(last.timeIntervalSince(first)) > min, from < max else { return nil }
                var item = series
                item["id"] = instanceId
                item["recurrence"] = nil
                item["recurringEventId"] = id
                let to = from.addingTimeInterval(last.timeIntervalSince(first))
                if allDay {
                    let a = CalendarEventBody.day(from, in: zone), b = CalendarEventBody.day(to, in: zone)
                    item["start"] = ["date": a]
                    item["end"] = ["date": b]
                    item["originalStartTime"] = ["date": a]
                } else {
                    item["start"] = ["dateTime": CalendarClient.rfc3339(from)]
                    item["end"] = ["dateTime": CalendarClient.rfc3339(to)]
                    item["originalStartTime"] = ["dateTime": CalendarClient.rfc3339(from)]
                }
                return item
            }
        }

        /// An instance its series' edited rule no longer has: after an
        /// `UNTIL` ("This and following", PR 5).
        static func beyondEnd(_ item: [String: Any], master: [String: Any]?) -> Bool {
            guard let lines = master?["recurrence"] as? [String],
                  let until = lines.lazy.compactMap(CalendarRecurrenceSplit.Rule.init).first?["UNTIL"],
                  let original = (item["originalStartTime"] as? [String: Any])?["dateTime"] as? String,
                  let start = CalendarClient.parseDateTime(original) else { return false }
            if let end = CalendarRecurrenceSplit.parseUTC(until) { return start > end }
            guard let day = CalendarRecurrenceSplit.Day(until) else { return false }
            return CalendarRecurrenceSplit.Day(start, in: .current) > day
        }

        /// The item's series was deleted: its instances go with it, those
        /// changed on their own too, as Google's. Called under the lock.
        private func seriesDeleted(_ item: [String: Any], calendarId: String) -> Bool {
            (item["recurringEventId"] as? String).map { deleted.contains(key(calendarId, $0)) } ?? false
        }

        /// An instance as its series' master now has it: gone with the
        /// master; else its text and time of day (on its own date) from the
        /// master's edit, if any. Called under the lock.
        private func seriesApplied(_ item: [String: Any], calendarId: String, zone: TimeZone) -> [String: Any]? {
            guard let series = item["recurringEventId"] as? String else { return item }
            guard !deleted.contains(key(calendarId, series)) else { return nil }
            guard let master = edited[key(calendarId, series)] else { return item }
            if Self.beyondEnd(item, master: master) { return nil }
            var next = item
            for field in ["summary", "location", "description", "colorId", "attendees", "transparency",
                          "visibility", "reminders"] {
                next[field] = master[field]
            }
            func instant(_ value: Any?) -> Date? {
                ((value as? [String: Any])?["dateTime"] as? String).flatMap(CalendarClient.parseDateTime)
            }
            if let masterStart = instant(master["start"]), let masterEnd = instant(master["end"]),
               let start = instant(item["start"]) {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = zone
                var parts = calendar.dateComponents([.year, .month, .day], from: start)
                let clock = calendar.dateComponents([.hour, .minute], from: masterStart)
                parts.hour = clock.hour
                parts.minute = clock.minute
                let moved = calendar.date(from: parts) ?? start
                // The master's zone, when it has one (a zone change, DEC-129).
                let masterZone = (master["start"] as? [String: Any])?["timeZone"] as? String
                func field(_ at: Date) -> [String: String] {
                    var value = ["dateTime": CalendarClient.rfc3339(at)]
                    value["timeZone"] = masterZone
                    return value
                }
                next["start"] = field(moved)
                next["end"] = field(moved.addingTimeInterval(masterEnd.timeIntervalSince(masterStart)))
            }
            let version = (master["etag"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            next["etag"] = "\"s\(version)\""
            return next
        }

        /// Nil when the client-made id is taken (Google's 409).
        func insert(_ body: [String: Any], calendarId: String) -> [String: Any]? {
            lock.withLock {
                counter += 1
                let id = body["id"] as? String ?? "created\(counter)"
                guard !created.values.joined().contains(where: { $0["id"] as? String == id }) else { return nil }
                var item = body
                item["id"] = id
                item["status"] = "confirmed"
                item["etag"] = "\"1\""
                item["organizer"] = ["email": calendarId, "self": true] as [String: Any]
                item["htmlLink"] = "https://www.google.com/calendar/event?eid=created\(counter)"
                if let guests = body["attendees"] as? [[String: Any]] {
                    item["attendees"] = guests.map { $0.merging(["responseStatus": "needsAction"]) { old, _ in old } }
                }
                // Google makes the Meet link later: the insert says pending,
                // the next read has the link.
                var stored = item
                if body["conferenceData"] != nil {
                    item["conferenceData"] = ["createRequest": ["status": ["statusCode": "pending"]]]
                    stored["conferenceData"] = ["entryPoints": [[
                        "entryPointType": "video", "uri": "https://meet.google.com/new-demo-mtg",
                        "label": "meet.google.com/new-demo-mtg"]]]
                    stored["hangoutLink"] = "https://meet.google.com/new-demo-mtg"
                }
                created[calendarId, default: []].append(stored)
                return item
            }
        }

        /// The item as it stands, or nil when deleted or never there.
        func current(calendarId: String, eventId: String, generated: [String: Any]?,
                     zone: TimeZone) -> [String: Any]? {
            lock.withLock {
                guard !deleted.contains(key(calendarId, eventId)) else { return nil }
                if let item = created[calendarId]?.first(where: { $0["id"] as? String == eventId }) { return item }
                if let item = edited[key(calendarId, eventId)] {
                    return seriesDeleted(item, calendarId: calendarId) ? nil : item
                }
                return generated.flatMap { seriesApplied($0, calendarId: calendarId, zone: zone) }
            }
        }

        /// A patch's keys over the item (null clears), a new ETag.
        func patch(_ item: [String: Any], with body: [String: Any], calendarId: String) -> [String: Any] {
            lock.withLock {
                var next = item
                for (name, value) in body {
                    if value is NSNull {
                        next[name] = nil
                    } else if let fields = value as? [String: Any], var inner = next[name] as? [String: Any],
                              name == "start" || name == "end" {
                        for (field, part) in fields { inner[field] = part is NSNull ? nil : part }
                        next[name] = inner
                    } else {
                        next[name] = value
                    }
                }
                let version = Int((item["etag"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\""))) ?? 1
                next["etag"] = "\"\(version + 1)\""
                store(next, calendarId: calendarId)
                return next
            }
        }

        func delete(calendarId: String, eventId: String) {
            lock.withLock {
                created[calendarId]?.removeAll { $0["id"] as? String == eventId }
                edited[key(calendarId, eventId)] = nil
                deleted.insert(key(calendarId, eventId))
            }
        }

        func add(_ item: [String: Any], calendarId: String) {
            lock.withLock { created[calendarId, default: []].append(item) }
        }

        private func store(_ item: [String: Any], calendarId: String) {
            guard let id = item["id"] as? String else { return }
            if let index = created[calendarId]?.firstIndex(where: { $0["id"] as? String == id }) {
                created[calendarId]?[index] = item
            } else {
                edited[key(calendarId, id)] = item
            }
        }
    }

    /// insert, patch, delete, move and the guest-list read, on the demo's
    /// own calendars. Nil for anything else (the read routes answer).
    private static func writeReply(_ request: URLRequest, path: String, query: [String: String],
                                   zone: TimeZone) -> (status: Int, body: Data)? {
        let method = request.httpMethod ?? "GET"
        let parts = path.components(separatedBy: "/calendars/").last?.components(separatedBy: "/") ?? []
        guard parts.count >= 2, parts[1] == "events",
              let calendarId = parts[0].removingPercentEncoding,
              calendars.contains(where: { $0.id == calendarId }) else { return nil }
        let object = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        func json(_ value: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: value)) ?? Data() }
        if parts.count == 2 {
            guard method == "POST", let object else { return nil }
            guard let item = writes.insert(object, calendarId: calendarId) else { return (409, Data()) }
            return (200, json(item))
        }
        guard let eventId = parts[2].removingPercentEncoding,
              let item = writes.current(calendarId: calendarId, eventId: eventId,
                                        generated: generated(calendarId: calendarId, eventId: eventId,
                                                             zone: zone), zone: zone) else {
            return (404, Data())
        }
        let ifMatch = request.value(forHTTPHeaderField: "If-Match")
        if method != "GET", let ifMatch, ifMatch != item["etag"] as? String { return (412, Data()) }
        switch (method, parts.count) {
        case ("GET", 3):
            return (200, json(item))
        case ("PATCH", 3):
            return (200, json(writes.patch(item, with: object ?? [:], calendarId: calendarId)))
        case ("DELETE", 3):
            writes.delete(calendarId: calendarId, eventId: eventId)
            return (204, Data())
        case ("GET", 4) where parts[3] == "instances":
            guard let list = instancesJSON(calendarId: calendarId, seriesId: eventId, query: query,
                                           zone: zone) else { return nil }
            return (200, list)
        case ("POST", 4) where parts[3] == "move":
            guard let destination = query["destination"],
                  calendars.contains(where: { $0.id == destination }) else { return (404, Data()) }
            writes.delete(calendarId: calendarId, eventId: eventId)
            var moved = item
            moved["organizer"] = ["email": destination, "self": true] as [String: Any]
            writes.add(moved, calendarId: destination)
            return (200, json(moved))
        default:
            return nil
        }
    }

    /// A generated event by id: its last eight characters are its day. The
    /// daily stand-up's series id is its master: the instance of two weeks
    /// ago without its series id, with a daily rule, so today's is not the
    /// series' first ("This and following events" is offered, PR 5).
    private static func generated(calendarId: String, eventId: String, zone: TimeZone) -> [String: Any]? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        if eventId == standupSeries {
            let today = calendar.startOfDay(for: Date())
            let first = calendar.date(byAdding: .day, value: -standupAge, to: today) ?? today
            let suffix = CalendarEventBody.day(first, in: zone).replacingOccurrences(of: "-", with: "")
            guard var master = dayItems(calendarId: calendarId, midnight: first, calendar: calendar)
                .first(where: { $0["id"] as? String == standupSeries + suffix }) else { return nil }
            master["id"] = standupSeries
            master["recurringEventId"] = nil
            master["originalStartTime"] = nil
            master["recurrence"] = ["RRULE:FREQ=DAILY"]
            return master
        }
        if let instance = writes.createdInstance(calendarId: calendarId, eventId: eventId, zone: zone) {
            return instance
        }
        guard eventId.count > 8 else { return nil }
        let digits = String(eventId.suffix(8))
        let day = "\(digits.prefix(4))-\(digits.dropFirst(4).prefix(2))-\(digits.suffix(2))"
        guard let midnight = CalendarSpan.localMidnight(day, in: zone) else { return nil }
        return dayItems(calendarId: calendarId, midnight: midnight, calendar: calendar)
            .first { $0["id"] as? String == eventId }
    }

    private static func overlaps(_ item: [String: Any], min: Date, max: Date, zone: TimeZone) -> Bool {
        func time(_ key: String) -> GEventDateTime? {
            guard let field = item[key] as? [String: Any] else { return nil }
            return GEventDateTime(date: field["date"] as? String, dateTime: field["dateTime"] as? String,
                                  timeZone: field["timeZone"] as? String)
        }
        guard let span = CalendarSpan.from(start: time("start"), end: time("end"), calendarTimeZone: nil,
                                           fallback: zone) else { return false }
        return span.start < max && span.end > min
    }
}
