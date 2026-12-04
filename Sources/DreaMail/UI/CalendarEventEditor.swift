import SwiftUI
import AppKit

/// Quick create and the full editor of the Calendar side panel (§10.3 and
/// §10.4 of `docs/calendar-side-panel-analysis.md`), as Google Calendar's:
/// the quick form has title, time, calendar, guests and a Meet link, and
/// "More options" opens the full one (all-day, place, description, colour,
/// the time zone shown). Fields the permission table refuses are dimmed.
/// Saving is the panel's (`CalendarPanelView`): this view only edits the
/// draft. Nothing logs (DEC-113).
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
    /// The event already has a video link: no "Add Google Meet".
    let hasVideo: Bool
    let busy: Bool
    /// A line under the description (the full editor only).
    var notice: String? = nil
    let onSave: () -> Void
    let onCancel: () -> Void
    let onMoreOptions: (() -> Void)?

    /// Google Calendar's names for the event palette's keys.
    static let colourNames = ["1": "Lavender", "2": "Sage", "3": "Grape", "4": "Flamingo", "5": "Banana",
                              "6": "Tangerine", "7": "Peacock", "8": "Graphite", "9": "Blueberry",
                              "10": "Basil", "11": "Tomato"]

    @State private var guestsText = ""
    @State private var guestsLoaded = false

    private var calendar: Calendar { Calendar.current }
    private var problem: String? { CalendarEventBody.problem(withGuests) }

    /// The draft with the guests as typed.
    private var withGuests: CalendarEventDraft {
        var d = draft
        d.guests = CalendarEventBody.addresses(guestsText)
        return d
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Add title", text: $draft.title)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 14, weight: .medium))
                .disabled(!permissions.editFields || original?.titleLossy == true)
                .accessibilityIdentifier("calendarEditorTitle")
            times
            calendarPicker
            guests
            if !hasVideo {
                Toggle("Add Google Meet video conferencing", isOn: $draft.addMeet)
                    .disabled(!permissions.addMeet)
                    .accessibilityIdentifier("calendarEditorMeet")
            }
            if full { moreFields }
            if let original, original.titleLossy || original.locationLossy || original.detailsLossy {
                Text("Text with formatting or over DreaMail's length limit can only be changed in Google Calendar.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = permissions.note {
                Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("calendarEditorNote")
            }
            if let problem {
                Text(problem).font(.system(size: 11)).foregroundStyle(.red)
                    .accessibilityIdentifier("calendarEditorProblem")
            }
            HStack {
                if let onMoreOptions {
                    Button("More options", action: onMoreOptions)
                        .accessibilityIdentifier("calendarEditorMoreOptions")
                }
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("calendarEditorCancel")
                Button("Save", action: onSave)
                .keyboardShortcut(.defaultAction)
                .disabled(busy || problem != nil || !permissions.canEdit && original != nil)
                .accessibilityIdentifier("calendarEditorSave")
            }
        }
        .padding(14)
        .frame(width: full ? 420 : 320, alignment: .leading)
        .onAppear {
            guard !guestsLoaded else { return }
            guestsLoaded = true
            guestsText = draft.guests.joined(separator: ", ")
        }
        // In step with the draft, so "More options" takes the guests along.
        .onChange(of: guestsText) {
            if permissions.editGuests { draft.guests = CalendarEventBody.addresses(guestsText) }
        }
        // A container: its identifier must not replace the fields' own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(full ? "calendarEventEditor" : "calendarQuickCreate")
    }

    // MARK: Time

    @ViewBuilder
    private var times: some View {
        VStack(alignment: .leading, spacing: 6) {
            if draft.isAllDay {
                HStack {
                    DatePicker("Starts", selection: startBinding, displayedComponents: .date)
                    DatePicker("Ends", selection: lastDayBinding, in: draft.start..., displayedComponents: .date)
                }
            } else {
                DatePicker("Starts", selection: startBinding, displayedComponents: [.date, .hourAndMinute])
                    .accessibilityIdentifier("calendarEditorStart")
                DatePicker("Ends", selection: $draft.end, displayedComponents: [.date, .hourAndMinute])
                    .accessibilityIdentifier("calendarEditorEnd")
            }
            HStack {
                Toggle("All day", isOn: allDayBinding)
                    .accessibilityIdentifier("calendarEditorAllDay")
                if full, !draft.isAllDay {
                    Spacer()
                    Text(zoneText)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("calendarEditorZone")
                }
            }
        }
        .font(.system(size: 12))
        .disabled(!permissions.editFields)
    }

    /// "Europe/Rome (GMT+01)": the zone the times are saved in.
    private var zoneText: String {
        let zone = TimeZone(identifier: draft.timeZone) ?? calendar.timeZone
        return "Time zone: \(zone.identifier) (\(CalendarDayLayout.zoneLabel(zone, at: draft.start)))"
    }

    /// Moving the start keeps the length, as Google Calendar does.
    private var startBinding: Binding<Date> {
        Binding(get: { draft.start }, set: { draft = draft.movingStart(to: $0, calendar: calendar) })
    }

    /// An all-day event's last day; the draft keeps the exclusive end.
    private var lastDayBinding: Binding<Date> {
        Binding(get: { calendar.date(byAdding: .day, value: -1, to: draft.end) ?? draft.start },
                set: { day in
                    let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day))
                    draft.end = next ?? draft.end
                })
    }

    private var allDayBinding: Binding<Bool> {
        Binding(get: { draft.isAllDay }, set: { allDay in
            let day = calendar.startOfDay(for: draft.start)
            if allDay {
                draft.start = day
                draft.end = calendar.date(byAdding: .day, value: 1, to: day) ?? draft.end
            } else {
                draft.start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
                draft.end = draft.start.addingTimeInterval(CalendarPanelNewEvent.defaultLength)
            }
            draft.isAllDay = allDay
        })
    }

    // MARK: Calendar, guests, more

    private var calendarPicker: some View {
        let accounts = calendars.reduce(into: [String]()) { if !$0.contains($1.accountId) { $0.append($1.accountId) } }
        return Picker("Calendar", selection: Binding(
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
        .font(.system(size: 12))
        .disabled(original != nil && !permissions.move)
        .accessibilityIdentifier("calendarEditorCalendar")
    }

    private var guests: some View {
        TextField("Add guests", text: $guestsText, axis: .vertical)
            .textFieldStyle(.roundedBorder)
            .lineLimit(1...3)
            .font(.system(size: 12))
            .disabled(!permissions.editGuests)
            .help("Email addresses, separated by commas")
            .accessibilityIdentifier("calendarEditorGuests")
    }

    @ViewBuilder
    private var moreFields: some View {
        TextField("Add location", text: $draft.location)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12))
            .disabled(!permissions.editFields || original?.locationLossy == true)
            .accessibilityIdentifier("calendarEditorLocation")
        VStack(alignment: .leading, spacing: 2) {
            Text("Description").font(.system(size: 11)).foregroundStyle(.secondary)
            TextEditor(text: $draft.details)
                .font(.system(size: 12))
                .frame(height: 90)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.3)))
                .disabled(!permissions.editFields || original?.detailsLossy == true)
                .accessibilityIdentifier("calendarEditorDescription")
            if let notice {
                Text(notice).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("calendarEditorNotice")
            }
        }
        if !palette.isEmpty {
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
            .font(.system(size: 12))
            .disabled(!permissions.changeColor)
            .accessibilityIdentifier("calendarEditorColour")
        }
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
