import Foundation

/// Where the panel's events come from.
///
/// This version has no network and no storage: only the fictional demo
/// inbox (`DREAMAIL_DEMO=1`) shows events, through a fake
/// `CalendarTransport` behind the real `CalendarClient`, so the client's
/// decoding and the day layout are exercised with nothing leaving the Mac.
/// With real accounts the grid is empty until the read-only data arrives
/// (PR 2 of the plan).
enum CalendarPanelSource {
    /// The events of `day` from every calendar of the source. Never throws:
    /// a failure shows an empty day.
    static func events(on day: DateInterval, demo: Bool,
                       zone: TimeZone = .current) async -> [CalendarDayEvent] {
        guard demo else { return [] }
        return (try? await CalendarPanelDemo.events(on: day, zone: zone)) ?? []
    }
}

/// Fictional calendars for the demo inbox, served by a fake transport.
/// `example.com` names only.
enum CalendarPanelDemo {
    struct DemoCalendar: Sendable {
        let id: String
        let name: String
        let colorHex: String
    }

    /// Google Calendar's default palette ("Peacock", "Sage", "Tangerine").
    static let calendars = [
        DemoCalendar(id: "you@example.com", name: "You", colorHex: "#039be5"),
        DemoCalendar(id: "team@example.com", name: "Team", colorHex: "#33b679"),
        DemoCalendar(id: "holidays@example.com", name: "Holidays", colorHex: "#f4511e"),
    ]

    /// The events of `day`, read through `CalendarClient` and the fake
    /// transport.
    static func events(on day: DateInterval, zone: TimeZone) async throws -> [CalendarDayEvent] {
        // Nothing real is read or sent: the token is a fixed string (no
        // Keychain read, no refresh) and the transport answers locally.
        let client = CalendarClient(
            grant: CalendarGrant(scopes: Set(CalendarScope.recommended)),
            tokens: CalendarTokenSource(accountId: DemoSeed.account, enabled: true,
                                        readRefreshToken: { _ in .value("demo") },
                                        refresh: { _ in ("demo", 3_600) }),
            transport: transport(zone: zone))
        var result: [CalendarDayEvent] = []
        for entry in try await client.calendars() {
            let page = try await client.events(calendarId: entry.id, in: day)
            let calendar = calendars.first { $0.id == entry.id }
            for event in page.events where event.status != "cancelled" {
                guard let span = CalendarSpan.from(start: event.start, end: event.end,
                                                   calendarTimeZone: page.calendarTimeZone,
                                                   fallback: zone) else { continue }
                result.append(CalendarDayEvent(
                    id: "\(entry.id)/\(event.id)", title: event.summary ?? "(No title)",
                    start: span.start, end: span.end, isAllDay: span.isAllDay,
                    colorHex: calendar?.colorHex ?? "#039be5",
                    calendarName: entry.summary ?? entry.id))
            }
        }
        return result
    }

    /// Answers `calendarList.list` and `events.list` from fixed data; any
    /// other request is a 404. Never touches the network.
    static func transport(zone: TimeZone) -> CalendarTransport {
        CalendarTransport { request in
            guard let url = request.url,
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw CalendarError.badResponse
            }
            let path = components.percentEncodedPath
            let query = Dictionary(
                (components.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                uniquingKeysWith: { first, _ in first })
            let body: Data
            if path.hasSuffix("/users/me/calendarList") {
                body = calendarListJSON()
            } else if let calendar = calendars.first(where: {
                path.hasSuffix("/calendars/\(CalendarClient.pathSegment($0.id))/events")
            }), let min = query["timeMin"].flatMap(CalendarClient.parseDateTime) {
                body = eventsJSON(calendarId: calendar.id, dayOf: min, zone: zone)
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

    private static func calendarListJSON() -> Data {
        let items: [[String: Any]] = calendars.enumerated().map { index, calendar -> [String: Any] in
            ["id": calendar.id, "summary": calendar.name, "primary": index == 0,
             "accessRole": index == 2 ? "reader" : "owner"]
        }
        return (try? JSONSerialization.data(withJSONObject: ["items": items])) ?? Data()
    }

    /// One fictional day, the same pattern on every day: overlaps (three at
    /// once at 10:00, a pair at 14:00), a short event, an evening event
    /// crossing midnight, and all-day events.
    private static func eventsJSON(calendarId: String, dayOf instant: Date, zone: TimeZone) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let midnight = calendar.startOfDay(for: instant)
        func at(_ hour: Int, _ minute: Int = 0) -> String {
            let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: midnight)
                ?? midnight
            return CalendarClient.rfc3339(date)
        }
        func nextDay(_ hour: Int, _ minute: Int) -> String {
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: midnight) ?? midnight
            let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: tomorrow)
                ?? tomorrow
            return CalendarClient.rfc3339(date)
        }
        func day(_ offset: Int) -> String {
            let date = calendar.date(byAdding: .day, value: offset, to: midnight) ?? midnight
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }
        func timed(_ id: String, _ title: String, _ start: String, _ end: String) -> [String: Any] {
            ["id": id, "status": "confirmed", "summary": title,
             "start": ["dateTime": start], "end": ["dateTime": end]]
        }
        func allDay(_ id: String, _ title: String, _ from: Int, _ to: Int) -> [String: Any] {
            ["id": id, "status": "confirmed", "summary": title,
             "start": ["date": day(from)], "end": ["date": day(to)]]
        }
        let items: [[String: Any]]
        switch calendarId {
        case "you@example.com":
            items = [
                timed("standup", "Daily stand-up", at(9), at(9, 15)),
                timed("review", "Design review", at(10), at(11, 30)),
                timed("focus", "Focus time", at(14), at(16)),
                timed("dinner", "Dinner with Alex", at(20), nextDay(0, 30)),
                allDay("trip", "Trip to Lisbon", -1, 2),
            ]
        case "team@example.com":
            items = [
                timed("sync", "Team sync", at(10), at(11)),
                timed("lunch", "Lunch & learn", at(10, 30), at(12)),
                timed("retro", "Sprint retro", at(15), at(16)),
                allDay("offsite", "Team offsite planning", 0, 1),
            ]
        default:
            items = [allDay("holiday", "Example Day", 0, 1)]
        }
        let list: [String: Any] = ["items": items, "timeZone": zone.identifier]
        return (try? JSONSerialization.data(withJSONObject: list)) ?? Data()
    }
}
