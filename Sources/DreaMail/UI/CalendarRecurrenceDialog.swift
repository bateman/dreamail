import SwiftUI

/// Google Calendar's "Custom recurrence" dialog, as in Gmail on the web
/// (DEC-132), opened from "Custom…" in the editor's "Repeat" menu:
/// "Repeat every" a number with arrows and day / week / month / year;
/// "Repeat on" the week's days as circles (week only); the day of the
/// month or its nth weekday (month only); "Ends": Never, On a date, After N
/// occurrences; Cancel and Done. The choices and their RRULE are
/// `CalendarCustomRecurrence`'s; this view only edits them. `zone` is the
/// editor's: the event's for a timed event, the Mac's for an all-day one.
struct CalendarRecurrenceDialog: View {
    typealias Day = CalendarRecurrenceSplit.Day

    @State private var value: CalendarCustomRecurrence
    let start: Date
    let zone: TimeZone
    /// The rule chosen, or nil for Cancel.
    let onDone: (CalendarCustomRecurrence?) -> Void
    /// The "On" date and the "After" count, kept while another end is
    /// chosen, as Gmail's fields keep theirs.
    @State private var endDay: Day
    @State private var endCount: Int

    private enum EndKind { case never, on, after }

    init(value: CalendarCustomRecurrence, start: Date, zone: TimeZone,
         onDone: @escaping (CalendarCustomRecurrence?) -> Void) {
        _value = State(initialValue: value)
        self.start = start
        self.zone = zone
        self.onDone = onDone
        var day = CalendarCustomRecurrence.defaultEndDay(start: start, zone: zone)
        // Gmail's "After" field starts at 13.
        var count = 13
        switch value.ends {
        case .on(let last): day = last
        case .after(let n): count = n
        case .never: break
        }
        _endDay = State(initialValue: day)
        _endCount = State(initialValue: count)
    }

    private var endKind: EndKind {
        switch value.ends {
        case .never: return .never
        case .on: return .on
        case .after: return .after
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Custom recurrence")
                .font(.title3)
            HStack(spacing: 8) {
                Text("Repeat every")
                CountField(value: $value.interval, range: CalendarCustomRecurrence.intervals,
                           label: "Repeat every", id: "calendarRecurrenceInterval")
                Picker("Repeat every", selection: $value.unit) {
                    ForEach(CalendarCustomRecurrence.Unit.allCases, id: \.self) { unit in
                        Text(unit.name(value.interval)).tag(unit)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("calendarRecurrenceUnit")
            }
            if value.unit == .week { repeatOn }
            if value.unit == .month { monthly }
            ends
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { onDone(nil) }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("calendarRecurrenceCancel")
                Button("Done") { onDone(value) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!value.isValid(start: start, zone: zone))
                    .accessibilityIdentifier("calendarRecurrenceDone")
            }
        }
        .font(.system(size: 13))
        .padding(24)
        .frame(width: 360, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendarRecurrenceDialog")
    }

    // MARK: Repeat on

    private var repeatOn: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Repeat on")
            HStack(spacing: 6) {
                ForEach(CalendarCustomRecurrence.mondayFirst, id: \.self) { weekday in
                    dayCircle(weekday)
                }
            }
        }
    }

    private func dayCircle(_ weekday: Int) -> some View {
        let on = value.weekdays.contains(weekday)
        let name = CalendarCustomRecurrence.dayNames[weekday]
        return Button {
            // As Gmail: the last day left stays.
            if on {
                if value.weekdays.count > 1 { value.weekdays.remove(weekday) }
            } else {
                value.weekdays.insert(weekday)
            }
        } label: {
            Text(String(name.prefix(1)))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(on ? Color.white : Color.primary)
                .frame(width: 26, height: 26)
                .background(Circle().fill(on ? Color.accentColor : Color.secondary.opacity(0.15)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityValue(on ? "on" : "off")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("calendarRecurrenceDay.\(CalendarRecurrenceSplit.weekdayCodes[weekday])")
    }

    // MARK: Month

    private var monthly: some View {
        Picker("Monthly", selection: $value.monthlyOn) {
            ForEach(CalendarCustomRecurrence.monthlyChoices(start: start, zone: zone), id: \.0) { choice in
                Text(choice.1).tag(choice.0)
            }
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityIdentifier("calendarRecurrenceMonthly")
    }

    // MARK: Ends

    private var ends: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ends")
            radio(.never, "Never", id: "calendarRecurrenceEndsNever")
            HStack(spacing: 8) {
                radio(.on, "On", id: "calendarRecurrenceEndsOn")
                DatePicker("Ends on", selection: endDate, in: startOfStartDay..., displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.field)
                    .environment(\.timeZone, zone)
                    .disabled(endKind != .on)
                    .accessibilityIdentifier("calendarRecurrenceUntil")
            }
            HStack(spacing: 8) {
                radio(.after, "After", id: "calendarRecurrenceEndsAfter")
                CountField(value: Binding(get: { endCount }, set: { n in
                    endCount = n
                    if endKind == .after { value.ends = .after(n) }
                }), range: CalendarCustomRecurrence.counts, label: "Occurrences", id: "calendarRecurrenceCount")
                .disabled(endKind != .after)
                Text(endCount == 1 ? "occurrence" : "occurrences")
                    .foregroundStyle(endKind == .after ? Color.primary : Color.secondary)
            }
        }
    }

    private var startOfStartDay: Date {
        Day(start, in: zone).date(at: (0, 0, 0), in: zone) ?? start
    }

    /// The "On" field: noon of the day, in the event's zone.
    private var endDate: Binding<Date> {
        Binding(get: { endDay.date(at: (12, 0, 0), in: zone) ?? start },
                set: { date in
                    endDay = Day(date, in: zone)
                    if endKind == .on { value.ends = .on(endDay) }
                })
    }

    private func radio(_ kind: EndKind, _ title: String, id: String) -> some View {
        let on = endKind == kind
        return Button {
            switch kind {
            case .never: value.ends = .never
            case .on: value.ends = .on(endDay)
            case .after: value.ends = .after(endCount)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(on ? Color.accentColor : Color.secondary)
                Text(title)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: 64, alignment: .leading)
        .accessibilityLabel(title)
        .accessibilityValue(on ? "on" : "off")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

/// A number typed or stepped with arrows, as Gmail's fields: a typed
/// number outside `range` is not taken (the field shows the value again
/// on Return).
private struct CountField: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let label: String
    let id: String
    @State private var text = ""

    var body: some View {
        HStack(spacing: 2) {
            TextField(label, text: $text)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 48)
                .accessibilityLabel(label)
                .accessibilityIdentifier(id)
                .onChange(of: text) {
                    if let n = Int(text.trimmingCharacters(in: .whitespaces)), range.contains(n), n != value {
                        value = n
                    }
                }
                .onSubmit { text = String(value) }
            Stepper(label, value: $value, in: range)
                .labelsHidden()
                .accessibilityIdentifier(id + "Stepper")
        }
        .onAppear { text = String(value) }
        .onChange(of: value) { if Int(text) != value { text = String(value) } }
    }
}
