import SwiftUI
import AppKit

/// An event's details (§10.2 of
/// `docs/calendar-side-panel-analysis.md`): title, time with zone, a note
/// for a series, place, "Join with Google Meet" (https on meet.google.com
/// only), other video links and phone numbers as plain text, attendees with
/// their answers, the description as plain text with its links in view,
/// calendar and account, and "Open in Google Calendar". With `actions`: edit
/// and delete (PR 3), and Yes / No / Maybe for an invitation (PR 4).
///
/// Everything here was written by whoever made the event (an invitation's
/// sender): no HTML is rendered and every link shows where it goes.
/// Nothing logs (DEC-113).
struct CalendarEventPopover: View {
    let event: CalendarDayEvent
    /// Edit and delete (PR 3), as the permission table allows; nil for a
    /// busy block.
    var actions: Actions? = nil

    struct Actions {
        let permissions: CalendarPanelPermissions
        let onEdit: () -> Void
        let onDelete: () -> Void
        /// Yes / No / Maybe (PR 4): the invitation card's calendar path.
        var onRespond: (CalendarResponse) -> Void = { _ in }
    }

    private var record: CalendarPanelEventRecord? { event.record }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(CalendarPanelView.color(event.colorHex)).frame(width: 10, height: 10)
                    Text(event.title)
                        .font(.system(size: 15, weight: .semibold))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("calendarPopoverTitle")
                }
                Text(Self.when(event))
                    .font(.system(size: 12))
                    .accessibilityIdentifier("calendarPopoverTime")
                if let actions { actionRow(actions) }
                if let actions, actions.permissions.isGuest, let record { answerRow(actions, record: record) }
                switch record?.conferenceStatus {
                case "pending"?:
                    Label("Meet link pending", systemImage: "video")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .accessibilityIdentifier("calendarPopoverMeetPending")
                case "failure"?:
                    Label("Saved without a Google Meet link", systemImage: "video.slash")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                default:
                    EmptyView()
                }
                if record?.recurringEventId != nil {
                    Label("Part of a recurring series", systemImage: "repeat")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                if let record, !record.busyOnly {
                    details(record)
                }
                Divider()
                Label("\(event.calendarName) · \(record?.accountId ?? "")", systemImage: "calendar")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("calendarPopoverCalendar")
                if let record,
                   let url = CalendarPanelLinks.googleCalendar(record.htmlLink, accountId: record.accountId) {
                    Link("Open in Google Calendar", destination: url)
                        .font(.system(size: 12))
                        .help(url.absoluteString)
                        .accessibilityIdentifier("calendarPopoverOpenInGoogle")
                }
            }
            .padding(14)
            .frame(width: 320, alignment: .leading)
        }
        .frame(maxHeight: 480)
        .accessibilityIdentifier("calendarEventPopover")
    }

    /// Edit and delete, dimmed with the reason when the table refuses them
    /// (§10.4): read-only calendars, recurring events, offline, a guest.
    private func actionRow(_ actions: Actions) -> some View {
        let p = actions.permissions
        let removeOnly = p.deleteRemovesOwnCopyOnly
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Button(action: actions.onEdit) { Label("Edit event", systemImage: "pencil") }
                    .disabled(!p.canEdit)
                    .help(p.canEdit ? "Edit event" : (p.note ?? "Edit event"))
                    .accessibilityIdentifier("calendarPopoverEdit")
                Button(action: actions.onDelete) {
                    Label(removeOnly ? "Remove from calendar" : "Delete event", systemImage: "trash")
                }
                .disabled(!p.delete)
                .help(p.delete ? (removeOnly ? "Remove from calendar" : "Delete event") : (p.note ?? "Delete event"))
                .accessibilityIdentifier("calendarPopoverDelete")
            }
            .labelStyle(.titleAndIcon)
            .buttonStyle(.borderless)
            .font(.system(size: 12))
            if let note = p.note {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("calendarPopoverNote")
            }
        }
    }

    private struct Answer {
        let response: CalendarResponse
        let title: String
        let identifier: String
    }

    private static let answers = [
        Answer(response: .accepted, title: "Yes", identifier: "calendarPopoverRSVPYes"),
        Answer(response: .declined, title: "No", identifier: "calendarPopoverRSVPNo"),
        Answer(response: .tentative, title: "Maybe", identifier: "calendarPopoverRSVPMaybe"),
    ]

    /// "Going?" with Yes / No / Maybe, as Google Calendar's popover, the
    /// user's answer selected. Dimmed with the reason where the invitation
    /// card would answer by e-mail instead (DEC-100) or offline.
    private func answerRow(_ actions: Actions, record: CalendarPanelEventRecord) -> some View {
        let p = actions.permissions
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Going?").font(.system(size: 12, weight: .medium))
                ForEach(Self.answers, id: \.title) { answer in
                    let chosen = record.selfResponse == answer.response.rawValue
                    Button { actions.onRespond(answer.response) } label: {
                        HStack(spacing: 3) {
                            if chosen { Image(systemName: "checkmark") }
                            Text(answer.title)
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(chosen ? .accentColor : nil)
                    .controlSize(.small)
                    .disabled(!p.respond)
                    .accessibilityValue(chosen ? "selected" : "")
                    .help(p.respond ? answer.title : (p.respondNote ?? answer.title))
                    .accessibilityIdentifier(answer.identifier)
                }
            }
            if let note = p.respondNote {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("calendarPopoverRSVPNote")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendarPopoverRSVP")
    }

    @ViewBuilder
    private func details(_ record: CalendarPanelEventRecord) -> some View {
        if !record.location.isEmpty {
            Label {
                Text(record.location).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "mappin.and.ellipse")
            }
            .font(.system(size: 12))
            .accessibilityIdentifier("calendarPopoverLocation")
        }
        let points = record.entryPointList
        if let join = CalendarPanelLinks.meetJoin(hangoutLink: record.hangoutLink, entryPoints: points) {
            Link(destination: join) {
                Label("Join with Google Meet", systemImage: "video")
            }
            .buttonStyle(.borderedProminent)
            .help(join.absoluteString)
            .accessibilityIdentifier("calendarPopoverJoin")
        }
        // A meeting link pasted in the place or description, when the event
        // has no conference of its own.
        if CalendarPanelLinks.meetJoin(hangoutLink: record.hangoutLink, entryPoints: points) == nil,
           CalendarPanelLinks.otherVideo(entryPoints: points) == nil,
           let pasted = CalendarPastedMeeting.find(location: record.location, details: record.details) {
            Link(destination: pasted.url) {
                Label("Join with \(pasted.service)", systemImage: "video")
            }
            .buttonStyle(.borderedProminent)
            .help(pasted.url.absoluteString)
            .accessibilityIdentifier("calendarPopoverPastedJoin")
        }
        if let video = CalendarPanelLinks.otherVideo(entryPoints: points) {
            Label {
                Link(video.absoluteString, destination: video)
            } icon: {
                Image(systemName: "video")
            }
            .font(.system(size: 12))
            .accessibilityIdentifier("calendarPopoverVideo")
        }
        ForEach(CalendarPanelLinks.phones(entryPoints: points), id: \.self) { phone in
            Label(phone, systemImage: "phone")
                .font(.system(size: 12))
                .textSelection(.enabled)
        }
        attendees(record)
        if !record.details.isEmpty {
            Text(PlainTextLinks.attributed(record.details))
                .font(.system(size: 12))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("calendarPopoverDescription")
        }
    }

    @ViewBuilder
    private func attendees(_ record: CalendarPanelEventRecord) -> some View {
        let list = record.attendeeList
        if record.guestsHidden {
            Label("Guest list hidden", systemImage: "person.2")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        } else if !list.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Label("\(list.count) guests", systemImage: "person.2")
                    .font(.system(size: 12, weight: .medium))
                Text(Self.counts(list))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("calendarPopoverCounts")
                ForEach(Array(list.enumerated()), id: \.offset) { _, guest in
                    HStack(spacing: 6) {
                        Image(systemName: Self.icon(guest.response))
                            .foregroundStyle(Self.tint(guest.response))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(guest.name ?? guest.email).lineLimit(1)
                            if guest.isOrganizer {
                                Text("Organizer").font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .font(.system(size: 12))
                    .help(guest.email)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel([guest.name ?? guest.email, guest.isOrganizer ? "organizer" : nil,
                                         Self.responseLabel(guest.response)]
                        .compactMap { $0 }.joined(separator: ", "))
                }
                if record.attendeesOmitted {
                    Text("More guests not shown")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("calendarPopoverGuests")
        }
    }

    // MARK: Text (pure)

    /// "Monday, 1 December · 10:00 – 11:30 (GMT+01)", or the dates of an
    /// all-day event (end exclusive).
    static func when(_ event: CalendarDayEvent, calendar: Calendar = .current) -> String {
        let date = Date.FormatStyle(date: .complete, time: .omitted)
        if event.isAllDay {
            let last = calendar.date(byAdding: .day, value: -1, to: event.end) ?? event.start
            let first = event.start.formatted(date)
            return last > event.start ? "\(first) – \(last.formatted(date))" : first
        }
        let zone = CalendarDayLayout.zoneLabel(calendar.timeZone, at: event.start)
        let sameDay = calendar.isDate(event.start, inSameDayAs: event.end)
            || (event.end == calendar.startOfDay(for: event.end)
                && event.end.timeIntervalSince(event.start) <= 86_400)
        let start = event.start.formatted(date: .omitted, time: .shortened)
        if sameDay {
            let end = event.end.formatted(date: .omitted, time: .shortened)
            return "\(event.start.formatted(date)) · \(start) – \(end) (\(zone))"
        }
        return "\(event.start.formatted(date)) \(start) – "
            + "\(event.end.formatted(date)) \(event.end.formatted(date: .omitted, time: .shortened)) (\(zone))"
    }

    /// "3 yes, 1 no, 1 maybe, 1 awaiting".
    static func counts(_ guests: [CalendarPanelAttendee]) -> String {
        let order: [(String?, String)] = [("accepted", "yes"), ("declined", "no"),
                                          ("tentative", "maybe"), ("needsAction", "awaiting")]
        return order.compactMap { response, word in
            let n = guests.filter { ($0.response ?? "needsAction") == response }.count
            return n > 0 ? "\(n) \(word)" : nil
        }.joined(separator: ", ")
    }

    static func responseLabel(_ response: String?) -> String? {
        switch response {
        case "accepted": return "accepted"
        case "declined": return "declined"
        case "tentative": return "maybe"
        case "needsAction": return "not answered"
        default: return nil
        }
    }

    private static func icon(_ response: String?) -> String {
        switch response {
        case "accepted": return "checkmark.circle.fill"
        case "declined": return "xmark.circle.fill"
        case "tentative": return "questionmark.circle.fill"
        default: return "circle"
        }
    }

    private static func tint(_ response: String?) -> Color {
        switch response {
        case "accepted": return .green
        case "declined": return .red
        case "tentative": return .orange
        default: return .secondary
        }
    }
}
