import Foundation

/// Compose "⋮" → "Help me schedule" (DEC-188): meeting times the sender
/// proposes, shown in the body as Gmail's card. Pure: the slots, the card's
/// HTML and text, the links and the form a draft keeps it in.
///
/// In the editor the card is compose state, not text; what is saved and
/// sent carries it as a fenced block (`fence`) in the Markdown body, which
/// `Markdown.toHTML` renders as the card and `Markdown.plainText` as the
/// text form, and which a draft reopens from (`extract`).
struct MeetingProposal: Equatable, Sendable {
    /// Gmail's duration menu.
    static let durations = [15, 30, 45, 60, 90, 120]
    static let defaultMinutes = 60
    /// The fence's info string.
    static let fenceInfo = "dreamail-meeting"
    /// A proposal read from a body keeps at most this many times.
    static let maxSlots = 40

    /// The zone the times are written in (the sender's).
    var zone: TimeZone
    var minutes: Int = MeetingProposal.defaultMinutes
    /// Slot starts, earliest first, no duplicates.
    var starts: [Date]
    /// The sender: the event's title is "Meeting with <name>", and the
    /// sender is its guest.
    var organizerName: String
    var organizerEmail: String
    /// More guests, from the window's Guests tab.
    var guests: [String] = []
    /// The times were picked in the window ("Custom dates"), not suggested.
    var custom = false

    var title: String {
        "Meeting with \(organizerName.isEmpty ? organizerEmail : organizerName)"
    }

    func end(of start: Date) -> Date { start.addingTimeInterval(TimeInterval(minutes * 60)) }

    var spans: [DateInterval] { starts.map { DateInterval(start: $0, end: end(of: $0)) } }

    /// Sorted, without duplicates.
    static func normalized(_ starts: [Date]) -> [Date] {
        Array(Set(starts)).sorted()
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}

// MARK: - Suggested times

/// Gmail's suggestion: a few free times in the next working days, within
/// working hours, one in the morning and one in the afternoon of a day.
enum MeetingSlots {
    /// Gmail's default working hours.
    static let workStart = 9, workEnd = 17
    /// Candidate starts every half hour.
    static let step = 30
    /// Morning and afternoon windows: (first hour, preferred hour, end hour).
    static let windows = [(9, 10, 12), (13, 14, workEnd)]
    static let suggestedCount = 4
    static let perDay = 2
    /// Working days looked at.
    static let lookahead = 14

    /// Up to `count` free starts after `now`, from the next working day on.
    /// Times are calendar arithmetic in `calendar`'s zone, so a DST change
    /// moves nothing: 10:00 stays 10:00 local. `busy` is half-open.
    static func suggest(after now: Date, minutes: Int, busy: [DateInterval], calendar: Calendar,
                        count: Int = suggestedCount) -> [Date] {
        var picked: [Date] = []
        let length = TimeInterval(minutes * 60)
        var day = calendar.startOfDay(for: now)
        var looked = 0
        while picked.count < count, looked < lookahead {
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
            guard !calendar.isDateInWeekend(day) else { continue }
            looked += 1
            var today = 0
            for (first, preferred, last) in windows where today < perDay && picked.count < count {
                guard let limit = calendar.date(bySettingHour: last, minute: 0, second: 0, of: day) else { continue }
                // Preferred hour first, then the earlier half of the window.
                let candidates = halfHours(from: preferred, to: last, on: day, calendar: calendar)
                    + halfHours(from: first, to: preferred, on: day, calendar: calendar)
                let free = candidates.first { start in
                    let span = DateInterval(start: start, duration: length)
                    return start > now && span.end <= limit
                        && !(busy + picked.map { DateInterval(start: $0, duration: length) })
                            .contains { $0.start < span.end && span.start < $0.end }
                }
                if let free {
                    picked.append(free)
                    today += 1
                }
            }
        }
        return picked.sorted()
    }

    private static func halfHours(from: Int, to: Int, on day: Date, calendar: Calendar) -> [Date] {
        stride(from: from * 60, to: to * 60, by: step).compactMap {
            calendar.date(bySettingHour: $0 / 60, minute: $0 % 60, second: 0, of: day)
        }
    }
}

// MARK: - Links

extension MeetingProposal {
    /// Google Calendar's event-create page, filled in (DEC-189): the time,
    /// "Meeting with <sender>", the sender and the guests as guests.
    /// The recipient saves it in their own calendar; nothing is booked.
    func eventLink(for start: Date) -> URL {
        let stamp = Self.utcStamp
        let add = ([organizerEmail] + guests).filter { !$0.isEmpty }.joined(separator: ",")
        var query = [("action", "TEMPLATE"), ("text", title),
                     ("dates", "\(stamp.string(from: start))/\(stamp.string(from: end(of: start)))")]
        if !add.isEmpty { query.append(("add", add)) }
        return Self.url("https://calendar.google.com/calendar/render", query: query)
    }

    /// "View in Calendar": the recipient's Google Calendar on the week of
    /// the first time.
    var calendarLink: URL {
        let day = calendar.dateComponents([.year, .month, .day], from: starts.first ?? Date())
        return URL(string: "https://calendar.google.com/calendar/r/week/\(day.year ?? 2000)/\(day.month ?? 1)/\(day.day ?? 1)")
            ?? URL(string: "https://calendar.google.com/calendar/r")!
    }

    private static let utcStamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter
    }()

    /// Only unreserved characters (and the `/` between the two times)
    /// stay as they are: `+` in an address must not read as a space, `&`
    /// in a name must not end the value.
    private static func url(_ base: String, query: [(String, String)]) -> URL {
        let allowed = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        let encoded = query.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }
        return URL(string: base + "?" + encoded.joined(separator: "&"))!
    }
}

// MARK: - Text

extension MeetingProposal {
    /// "Central European Time - Rome (GMT+01:00)", at the first time.
    func zoneLine(locale: Locale = .current) -> String {
        let instant = starts.first ?? Date()
        // Gmail writes the generic name ("Central European Time") and the
        // offset of the day.
        let name = zone.localizedName(for: .generic, locale: locale) ?? zone.identifier
        let city = zone.identifier.split(separator: "/").last.map {
            $0.replacingOccurrences(of: "_", with: " ")
        } ?? zone.identifier
        let seconds = zone.secondsFromGMT(for: instant)
        let offset = String(format: "GMT%@%02d:%02d", seconds < 0 ? "-" : "+",
                            abs(seconds) / 3600, abs(seconds) % 3600 / 60)
        return zone.identifier.contains("/") ? "\(name) - \(city) (\(offset))" : "\(name) (\(offset))"
    }

    /// The times grouped by day, in the proposal's zone.
    func days(locale: Locale = .current) -> [(heading: String, slots: [(label: String, start: Date)])] {
        let calendar = self.calendar
        let heading = Self.formatter("EEEMMMMd", zone: zone, locale: locale)
        let time = Self.formatter("jmm", zone: zone, locale: locale)
        var out: [(heading: String, slots: [(label: String, start: Date)])] = []
        var lastDay: Date?
        for start in starts {
            let label = "\(time.string(from: start)) – \(time.string(from: end(of: start)))"
            let day = calendar.startOfDay(for: start)
            if day == lastDay, !out.isEmpty {
                out[out.count - 1].slots.append((label, start))
            } else {
                out.append((heading.string(from: start), [(label, start)]))
                lastDay = day
            }
        }
        return out
    }

    /// "Thu, Dec 10 · 10:00 – 11:00": the window's Times list.
    func listLabel(for start: Date, locale: Locale = .current) -> String {
        let day = Self.formatter("EEEMMMd", zone: zone, locale: locale)
        let time = Self.formatter("jmm", zone: zone, locale: locale)
        return "\(day.string(from: start)) · \(time.string(from: start)) – \(time.string(from: end(of: start)))"
    }

    private static func formatter(_ template: String, zone: TimeZone, locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = zone
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    /// Gmail's "Change to text format": Markdown the editor takes, each
    /// time a link (`label <url>` in text/plain, a link in HTML).
    func textForm(locale: Locale = .current) -> String {
        var lines = [zoneLine(locale: locale)]
        for day in days(locale: locale) {
            lines.append("")
            lines.append("**\(day.heading)**")
            lines += day.slots.map { "[\($0.label)](\(eventLink(for: $0.start).absoluteString))" }
        }
        return lines.joined(separator: "\n")
    }

    /// The card as sent: a table with inline styles, so clients without
    /// style sheets (Outlook, Apple Mail, Gmail) draw it alike.
    func cardHTML(locale: Locale = .current) -> String {
        func text(_ s: String) -> String { ComposeLinks.escapeText(s) }
        func attr(_ url: URL) -> String { ComposeLinks.escapeAttribute(url.absoluteString) }
        let font = "font-family:Arial,Helvetica,sans-serif;font-size:14px;"
        var html = "<table role=\"presentation\" cellpadding=\"0\" cellspacing=\"0\" border=\"0\" "
            + "style=\"border-collapse:separate;background-color:#f0f4f9;border-radius:16px;margin:8px 0;\">"
            + "<tr><td style=\"padding:16px 20px;\">"
            + "<div style=\"\(font)color:#444746;padding-bottom:8px;\">\(text(zoneLine(locale: locale)))</div>"
        for day in days(locale: locale) {
            html += "<div style=\"\(font)color:#1f1f1f;font-weight:bold;padding:8px 0;\">\(text(day.heading))</div><div>"
            for slot in day.slots {
                html += "<a href=\"\(attr(eventLink(for: slot.start)))\" style=\"\(font)display:inline-block;"
                    + "margin:0 8px 8px 0;padding:8px 16px;border:1px solid #c4c7c5;border-radius:18px;"
                    + "color:#0b57d0;text-decoration:none;white-space:nowrap;\">\(text(slot.label))</a>"
            }
            html += "</div>"
        }
        html += "<div style=\"padding-top:8px;\"><a href=\"\(attr(calendarLink))\" "
            + "style=\"\(font)color:#0b57d0;text-decoration:none;\">View in Calendar</a></div>"
            + "</td></tr></table>"
        return html
    }
}

// MARK: - In the body

extension MeetingProposal {
    /// The block a saved or sent body carries.
    var fence: String {
        var lines = ["```\(Self.fenceInfo)", "zone \(zone.identifier)", "minutes \(minutes)",
                     "name \(Self.oneLine(organizerName))", "email \(organizerEmail)"]
        lines += guests.map { "guest \($0)" }
        if custom { lines.append("custom 1") }
        let stamp = ISO8601DateFormatter()
        lines += starts.map { "slot \(stamp.string(from: $0))" }
        lines.append("```")
        return lines.joined(separator: "\n")
    }

    /// The proposal of a fence's inner lines; nil unless every line is
    /// one this type writes, with a known zone, a duration of 5 to 480
    /// minutes, addresses without spaces and at least one time.
    init?(fenceLines: [String]) {
        var zone: TimeZone?, minutes: Int?, name = "", email = "", guests: [String] = []
        var custom = false, starts: [Date] = []
        let stamp = ISO8601DateFormatter()
        for line in fenceLines {
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            let value = String(parts[1])
            switch parts[0] {
            case "zone": zone = TimeZone(identifier: value)
            case "minutes": minutes = Int(value)
            case "name": name = Self.oneLine(value)
            case "email": guard Self.isAddress(value) else { return nil }; email = value
            case "guest": guard Self.isAddress(value) else { return nil }; guests.append(value)
            case "custom": custom = value == "1"
            case "slot": guard let date = stamp.date(from: value) else { return nil }; starts.append(date)
            default: return nil
            }
        }
        guard let zone, let minutes, (5...480).contains(minutes), !starts.isEmpty,
              starts.count <= Self.maxSlots, guests.count <= Self.maxSlots else { return nil }
        self.init(zone: zone, minutes: minutes, starts: Self.normalized(starts), organizerName: name,
                  organizerEmail: email, guests: guests, custom: custom)
    }

    static func isAddress(_ s: String) -> Bool {
        s.contains("@") && s.count <= 320
            && !s.unicodeScalars.contains { CharacterSet.whitespacesAndNewlines.contains($0)
                || CharacterSet.controlCharacters.contains($0) || ",<>\"".unicodeScalars.contains($0) }
    }

    private static func oneLine(_ s: String) -> String {
        String(s.components(separatedBy: .newlines).joined(separator: " ").prefix(200))
    }

    /// `body` with the first proposal block taken out, and that proposal.
    /// Only the authored head is read: a quoted original is someone
    /// else's text, and a block there must never become the user's card.
    static func extract(from body: String) -> (body: String, proposal: MeetingProposal?) {
        let quote = ComposeQuote.quoteStart(in: body) ?? body.endIndex
        let tail = String(body[quote...])
        var lines = String(body[..<quote]).components(separatedBy: "\n")
        guard let open = lines.firstIndex(of: "```\(fenceInfo)"),
              let close = lines[(open + 1)...].firstIndex(of: "```"),
              let proposal = MeetingProposal(fenceLines: Array(lines[(open + 1)..<close])) else {
            return (body, nil)
        }
        var lower = open, upper = close + 1
        // The blank line `inserting` put before it goes with it.
        if lower > 0, lines[lower - 1].isEmpty { lower -= 1 }
        else if upper < lines.count, lines[upper].isEmpty { upper += 1 }
        lines.removeSubrange(lower..<upper)
        return (lines.joined(separator: "\n") + tail, proposal)
    }

    /// `body` with `proposal`'s block at the end of the authored text:
    /// before the signature and any quoted original, where the editor
    /// shows the card.
    static func inserting(_ proposal: MeetingProposal?, into body: String) -> String {
        guard let proposal else { return body }
        return inserting(block: proposal.fence, into: body)
    }

    /// `block` as its own paragraph there (the text form, too).
    static func inserting(block: String, into body: String) -> String {
        let quote = ComposeQuote.quoteStart(in: body) ?? body.endIndex
        let head = String(body[..<quote])
        let cut = ComposeSignature.lastDelimiter(in: head)?.blockStart ?? head.endIndex
        var text = String(head[..<cut])
        while text.last?.isNewline == true { text.removeLast() }
        let before = text.isEmpty ? "" : text + "\n\n"
        let after = String(head[cut...])
        let gap = after.isEmpty || after.hasPrefix("\n") ? "" : "\n\n"
        return before + block + gap + after + String(body[quote...])
    }
}
