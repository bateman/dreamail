import SwiftUI
import AppKit

/// Quick create and the full editor of the Calendar side panel (§10.3 and
/// §10.4 of `docs/calendar-side-panel-analysis.md`), laid out as Google
/// Calendar's quick editor in Gmail on the web: a large title without a
/// border, then one row per field with a grey icon in a fixed column and
/// dividers between rows: time (date and time chips, all day, time zone,
/// repeat), guests as chips, Google Meet, place, description, calendar
/// and colour; the blue Save at the bottom right. "More options" (quick
/// create) opens the same form in a sheet. Fields the permission table
/// refuses are dimmed. Saving is the panel's (`CalendarPanelView`): this
/// view only edits the draft. The description is plain text: DreaMail does
/// not write HTML descriptions (one with formatting is read-only here).
/// Nothing logs (DEC-113).
struct CalendarEventEditor: View {
    @Binding var draft: CalendarEventDraft
    /// Nil for a new event.
    let original: CalendarPanelEventRecord?
    let full: Bool
    /// Calendars the event can go to, grouped by account in the picker.
    let calendars: [CalendarPanelCalendarRecord]
    /// The event palette of the draft's account: key and `#rrggbb`.
    let palette: [(id: String, hex: String)]
    let permissions: CalendarPanelPermissions
    /// The event's video link (Meet first), shown in the Meet row.
    var videoLink: URL? = nil
    /// The event already has a video link, or one is being made: no
    /// "Add Google Meet".
    let hasVideo: Bool
    let busy: Bool
    /// A line under the description (the full editor only).
    var notice: String? = nil
    /// Save and "More options" get the draft with the guests still typed
    /// in the field, as Gmail takes them along.
    let onSave: (CalendarEventDraft) -> Void
    let onCancel: () -> Void
    let onMoreOptions: ((CalendarEventDraft) -> Void)?

    /// Google Calendar's names for the event palette's keys.
    static let colourNames = ["1": "Lavender", "2": "Sage", "3": "Grape", "4": "Flamingo", "5": "Banana",
                              "6": "Tangerine", "7": "Peacock", "8": "Graphite", "9": "Blueberry",
                              "10": "Basil", "11": "Tomato"]

    /// The guests field's text not yet a chip.
    @State private var guestInput = ""
    @State private var datePicked: DateField?
    @FocusState private var titleFocused: Bool

    private enum DateField: String, Identifiable {
        case start, end
        var id: String { rawValue }
    }

    /// A timed event's days and times are shown and picked in its own zone,
    /// as Google Calendar's editor; an all-day event's in the Mac's.
    private var calendar: Calendar {
        var c = Calendar.current
        if !draft.isAllDay { c.timeZone = zone }
        return c
    }
    private var width: CGFloat { full ? 460 : 380 }
    /// The fixed icon column, as `TokenAddressField`'s label column.
    private static let iconColumn: CGFloat = 30

    /// The draft with the guests as typed.
    private var committed: CalendarEventDraft {
        var d = draft
        d.guests = CalendarGuestChips.guests(chips: draft.guests, typed: guestInput)
        return d
    }

    private var problem: String? { CalendarEventBody.problem(committed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            title
                .padding(.bottom, 8)
            Divider()
            row("clock", "Time") { times }
            Divider()
            guests
            row("video", "Video conferencing") { meet }
            Divider()
            row("mappin.and.ellipse", "Location") {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Add location", text: $draft.location)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .disabled(!permissions.editFields || original?.locationLossy == true)
                        .accessibilityIdentifier("calendarEditorLocation")
                    // A pasted Zoom, Teams, Meet or Webex link: its join
                    // button, as the event's details will show it.
                    if let pasted = CalendarPastedMeeting.find(location: draft.location, details: "") {
                        Link(destination: pasted.url) {
                            Label("Join with \(pasted.service)", systemImage: "video")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .help(pasted.url.absoluteString)
                        .accessibilityIdentifier("calendarEditorLocationJoin")
                    }
                }
            }
            Divider()
            row("text.alignleft", "Description") { description }
            Divider()
            row("calendar", "Calendar") { calendarRow }
            notes
            buttons
        }
        .padding(16)
        .frame(width: width, alignment: .leading)
        // A container: its identifier must not replace the fields' own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(full ? "calendarEventEditor" : "calendarQuickCreate")
    }

    /// One field: its grey icon in the fixed column, then the field.
    private func row<Content: View>(_ symbol: String, _ name: String,
                                    @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .frame(width: Self.iconColumn, height: 22)
                .accessibilityLabel(name)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
    }

    // MARK: Title

    private var title: some View {
        TextField("Add title", text: $draft.title)
            .textFieldStyle(.plain)
            .font(.system(size: 20))
            .focused($titleFocused)
            .padding(.leading, Self.iconColumn + 6)
            .padding(.vertical, 4)
            // No border; Google's underline, blue and thicker on focus.
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(titleFocused ? Color.accentColor : Color.secondary.opacity(0.25))
                    .frame(height: titleFocused ? 2 : 1)
                    .padding(.leading, Self.iconColumn + 6)
            }
            .disabled(!permissions.editFields || original?.titleLossy == true)
            .accessibilityIdentifier("calendarEditorTitle")
            .onAppear { if original == nil { titleFocused = true } }
    }

    // MARK: Time

    private var times: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                dateChip(.start)
                if draft.isAllDay {
                    Text("–").foregroundStyle(.secondary)
                    dateChip(.end)
                } else {
                    startMenu
                    Text("–").foregroundStyle(.secondary)
                    endMenu
                    if !calendar.isDate(draft.start, inSameDayAs: draft.end) { dateChip(.end) }
                }
            }
            HStack(spacing: 12) {
                Toggle("All day", isOn: allDayBinding)
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("calendarEditorAllDay")
                if !draft.isAllDay { zoneLink }
            }
            repeatMenu
        }
        .font(.system(size: 13))
        .disabled(!permissions.editFields)
    }

    private func chip<Content: View>(@ViewBuilder _ label: () -> Content) -> some View {
        label()
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
    }

    /// "Friday, December 4": a click opens the month grid.
    private func dateChip(_ field: DateField) -> some View {
        let date = field == .start ? draft.start : (draft.isAllDay ? lastDay : draft.end)
        return Button { datePicked = field } label: {
            chip { Text(date.formatted(dayStyle)) }
        }
        .buttonStyle(.plain)
        .help(field == .start ? "Start date" : "End date")
        .accessibilityIdentifier(field == .start ? "calendarEditorDate" : "calendarEditorEndDate")
        .popover(item: Binding(get: { datePicked == field ? field : nil },
                               set: { if $0 == nil, datePicked == field { datePicked = nil } }),
                 arrowEdge: .bottom) { _ in
            CalendarDatePicker(selected: date, calendar: calendar) { day in
                pick(day, for: field)
                datePicked = nil
            }
        }
    }

    /// A new day, the time of day kept: the start keeps the length, as
    /// Google Calendar's; the end never goes before the start.
    private func pick(_ day: Date, for field: DateField) {
        let clock = calendar.dateComponents([.hour, .minute, .second],
                                            from: field == .start ? draft.start : draft.end)
        var parts = calendar.dateComponents([.year, .month, .day], from: day)
        parts.hour = clock.hour
        parts.minute = clock.minute
        parts.second = clock.second
        let moved = draft.isAllDay ? calendar.startOfDay(for: day) : calendar.date(from: parts) ?? day
        switch field {
        case .start:
            draft = draft.movingStart(to: moved, calendar: calendar)
        case .end where draft.isAllDay:
            draft.end = calendar.date(byAdding: .day, value: 1, to: max(moved, calendar.startOfDay(for: draft.start)))
                ?? draft.end
        case .end:
            draft.end = max(moved, draft.start)
        }
    }

    private var dayStyle: Date.FormatStyle {
        var style = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day()
        style.timeZone = calendar.timeZone
        return style
    }

    private func clock(_ date: Date) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    private var startMenu: some View {
        Menu {
            ForEach(CalendarTimeChoices.starts(on: draft.start, calendar: calendar), id: \.self) { time in
                Button(clock(time)) { draft = draft.movingStart(to: time, calendar: calendar) }
            }
        } label: {
            chip { Text(clock(draft.start)) }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Start time")
        .accessibilityIdentifier("calendarEditorStart")
    }

    private var endMenu: some View {
        Menu {
            ForEach(CalendarTimeChoices.ends(after: draft.start), id: \.self) { time in
                Button("\(clock(time)) \(CalendarTimeChoices.length(from: draft.start, to: time))") {
                    draft.end = time
                }
            }
        } label: {
            chip { Text(clock(draft.end)) }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("End time")
        .accessibilityIdentifier("calendarEditorEnd")
    }

    /// An all-day event's last day; the draft keeps the exclusive end.
    private var lastDay: Date {
        calendar.date(byAdding: .day, value: -1, to: draft.end) ?? draft.start
    }

    private var allDayBinding: Binding<Bool> {
        Binding(get: { draft.isAllDay }, set: { allDay in
            let mac = Calendar.current
            if allDay {
                // The day as shown (the event's zone), as a midnight on the Mac.
                var parts = calendar.dateComponents([.year, .month, .day], from: draft.start)
                parts.timeZone = mac.timeZone
                let day = mac.date(from: parts) ?? mac.startOfDay(for: draft.start)
                draft.start = day
                draft.end = mac.date(byAdding: .day, value: 1, to: day) ?? draft.end
            } else {
                // 9:00 of that day in the event's zone.
                var timed = mac
                timed.timeZone = zone
                var parts = mac.dateComponents([.year, .month, .day], from: draft.start)
                parts.hour = 9
                parts.timeZone = zone
                draft.start = timed.date(from: parts) ?? draft.start
                draft.end = draft.start.addingTimeInterval(CalendarPanelNewEvent.defaultLength)
            }
            draft.isAllDay = allDay
        })
    }

    // MARK: Time zone and repeat

    private var zone: TimeZone { TimeZone(identifier: draft.timeZone) ?? Calendar.current.timeZone }

    /// "(GMT+01) Europe/Rome", a link to the zones: as Google Calendar,
    /// the times keep their clock (10:00 stays 10:00) in the zone chosen.
    /// A recurring event's zone is changed in Google Calendar.
    private var zoneLink: some View {
        Menu {
            let mac = Calendar.current.timeZone.identifier
            Button("Mac's time zone (\(mac))") { draft = CalendarZoneChoices.moving(draft, to: mac) }
            Divider()
            ForEach(CalendarZoneChoices.all, id: \.0) { entry in
                Menu(entry.0) {
                    ForEach(entry.1, id: \.self) { id in
                        Button(id) { draft = CalendarZoneChoices.moving(draft, to: id) }
                    }
                }
            }
        } label: {
            Text("(\(CalendarDayLayout.zoneLabel(zone, at: draft.start))) \(zone.identifier)")
                .font(.system(size: 12))
                .foregroundStyle(Color.accentColor)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(original?.recurringEventId != nil)
        .help(original?.recurringEventId != nil ? CalendarEventBody.seriesZoneMessage : "Time zone")
        .accessibilityLabel("Time zone: \(zone.identifier)")
        .accessibilityIdentifier("calendarEditorZone")
    }

    /// Google's "Does not repeat" menu. A new event only; an existing one
    /// shows what it is ("Custom…" for a series: its rule is not read
    /// here) and is changed in Google Calendar.
    @ViewBuilder
    private var repeatMenu: some View {
        if let original {
            let series = original.recurringEventId != nil
            Picker("Repeat", selection: .constant(series)) {
                Text("Does not repeat").tag(false)
                Text("Custom…").tag(true)
            }
            .labelsHidden()
            .fixedSize()
            .disabled(true)
            .help(series ? "To change how this event repeats, use Google Calendar."
                  : "To make this event repeat, use Google Calendar.")
            .accessibilityIdentifier("calendarEditorRepeat")
        } else {
            Picker("Repeat", selection: $draft.repeats) {
                ForEach(CalendarRepeat.allCases, id: \.self) { option in
                    Text(option.title(start: draft.start, calendar: calendar)).tag(option)
                }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("calendarEditorRepeat")
        }
    }

    // MARK: Guests, Meet, description

    private var guests: some View {
        TokenAddressField(
            label: "Guests",
            tokens: Binding(get: { draft.guests },
                            set: { draft.guests = CalendarGuestChips.guests(chips: $0) }),
            draft: $guestInput,
            invalid: CalendarGuestChips.invalid(draft.guests),
            placeholder: "Add guests",
            icon: "person.2",
            fieldIdentifier: "calendarEditorGuests",
            suggestionWidth: width - 70)
            .disabled(!permissions.editGuests)
            .help("Email addresses: Return, comma or Tab makes each a guest")
    }

    @ViewBuilder
    private var meet: some View {
        if let videoLink {
            let isMeet = videoLink.host?.lowercased() == "meet.google.com"
            VStack(alignment: .leading, spacing: 2) {
                Link(isMeet ? "Join with Google Meet" : "Join video call", destination: videoLink)
                    .font(.system(size: 13, weight: .medium))
                    .accessibilityIdentifier("calendarEditorJoin")
                Text((videoLink.host ?? "") + videoLink.path)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .help(videoLink.absoluteString)
        } else if hasVideo {
            Text("Google Meet link pending")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("calendarEditorMeetPending")
        } else if draft.addMeet {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Google Meet video conferencing added")
                        .font(.system(size: 13, weight: .medium))
                    // Google makes the link when the event is saved: the
                    // API has no link before that (Gmail shows it at once).
                    Text("The link appears once the event is saved.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("calendarEditorMeetAdded")
                Spacer(minLength: 4)
                Button { draft.addMeet = false } label: {
                    Label("Remove Google Meet", systemImage: "xmark")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Remove Google Meet")
                .accessibilityIdentifier("calendarEditorMeetRemove")
            }
        } else {
            Button("Add Google Meet video conferencing") { draft.addMeet = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!permissions.addMeet)
                .accessibilityIdentifier("calendarEditorMeet")
        }
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextEditor(text: $draft.details)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(height: full ? 110 : 60)
                .overlay(alignment: .topLeading) {
                    if draft.details.isEmpty {
                        Text("Add description")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .allowsHitTesting(false)
                    }
                }
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
                .disabled(!permissions.editFields || original?.detailsLossy == true)
                .accessibilityIdentifier("calendarEditorDescription")
            if let notice {
                Text(notice).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("calendarEditorNotice")
            }
        }
    }

    // MARK: Calendar and colour

    private var calendarColour: String? {
        if let id = draft.colorId, let hex = palette.first(where: { $0.id == id })?.hex { return hex }
        return calendars.first { $0.accountId == draft.accountId && $0.calendarId == draft.calendarId }?.colorHex
    }

    private var calendarRow: some View {
        let accounts = calendars.reduce(into: [String]()) { if !$0.contains($1.accountId) { $0.append($1.accountId) } }
        return HStack(spacing: 8) {
            Circle()
                .fill(CalendarPanelView.color(calendarColour))
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)
            Picker("Calendar", selection: Binding(
                get: { "\(draft.accountId)\n\(draft.calendarId)" },
                set: { key in
                    let parts = key.components(separatedBy: "\n")
                    guard parts.count == 2 else { return }
                    if parts[0] != draft.accountId { draft.colorId = nil }
                    draft.accountId = parts[0]
                    draft.calendarId = parts[1]
                })) {
                ForEach(accounts, id: \.self) { account in
                    Section(account) {
                        ForEach(calendars.filter { $0.accountId == account }, id: \.calendarId) { entry in
                            Text(entry.name).tag("\(entry.accountId)\n\(entry.calendarId)")
                        }
                    }
                }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(original != nil && !permissions.move)
            .accessibilityIdentifier("calendarEditorCalendar")
            if full, !palette.isEmpty {
                Picker("Colour", selection: $draft.colorId) {
                    Text("Calendar colour").tag(String?.none)
                    ForEach(palette, id: \.id) { entry in
                        Label {
                            Text(Self.colourNames[entry.id] ?? entry.id)
                        } icon: {
                            Image(nsImage: Self.colourDot(entry.hex))
                        }
                        .tag(Optional(entry.id))
                    }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(!permissions.changeColor)
                .help("Event colour")
                .accessibilityIdentifier("calendarEditorColour")
            }
        }
        .font(.system(size: 13))
    }

    // MARK: Notes and buttons

    @ViewBuilder
    private var notes: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let original, original.titleLossy || original.locationLossy || original.detailsLossy {
                Text("Text with formatting or over DreaMail's length limit can only be changed in Google Calendar.")
                    .foregroundStyle(.secondary)
            }
            if let note = permissions.note {
                Text(note).foregroundStyle(.secondary)
                    .accessibilityIdentifier("calendarEditorNote")
            }
            if let problem {
                Text(problem).foregroundStyle(.red)
                    .accessibilityIdentifier("calendarEditorProblem")
            }
        }
        .font(.system(size: 11))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, Self.iconColumn + 6)
    }

    private var buttons: some View {
        HStack {
            if let onMoreOptions {
                Button("More options") { onMoreOptions(committed) }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("calendarEditorMoreOptions")
            }
            Spacer()
            Button("Cancel", role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("calendarEditorCancel")
            Button("Save") { onSave(committed) }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .keyboardShortcut(.defaultAction)
                .disabled(busy || problem != nil || !permissions.canEdit && original != nil)
                .accessibilityIdentifier("calendarEditorSave")
        }
        .padding(.top, 12)
    }
}

extension CalendarEventEditor {
    /// A palette dot as a coloured image that is not a template. In a macOS
    /// `Picker` menu a symbol with `foregroundStyle` is drawn as a template
    /// and every dot took the accent colour; an `NSImage` with
    /// `isTemplate = false` keeps its own colour.
    static func colourDot(_ hex: String?, diameter: CGFloat = 10) -> NSImage {
        let rgb = LabelRGB(hexString: hex) ?? LabelRGB(hex: 0x039BE5)
        let colour = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        let image = NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { rect in
            colour.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
