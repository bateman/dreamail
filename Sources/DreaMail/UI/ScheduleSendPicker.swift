import SwiftUI

/// Gmail's "Pick date & time" for Schedule send: the month on the left
/// (past days off), the date and time fields on the right, kept in step
/// with it and editable, then Cancel and Schedule send. A time whose
/// minute has passed, or a field that does not read as a date or time,
/// keeps Schedule send off and says why.
struct ScheduleSendPicker: View {
    let schedule: (Date) -> Void
    let cancel: () -> Void

    private let calendar = Calendar.current
    private let dateField = SendSchedule.dateFieldFormatter()
    private let timeField = SendSchedule.timeFieldFormatter()
    @State private var day: Date
    @State private var dateText: String
    @State private var timeText: String

    init(now: Date = Date(), schedule: @escaping (Date) -> Void, cancel: @escaping () -> Void) {
        self.schedule = schedule
        self.cancel = cancel
        let start = SendSchedule.pickDefault(now: now)
        _day = State(initialValue: start)
        _dateText = State(initialValue: SendSchedule.dateFieldFormatter().string(from: start))
        _timeText = State(initialValue: SendSchedule.timeFieldFormatter().string(from: start))
    }

    /// The picked moment, or nil while a field does not parse.
    private var picked: Date? {
        guard let date = dateField.date(from: dateText),
              let time = timeField.date(from: timeText) else { return nil }
        return SendSchedule.combine(day: date, time: time, calendar: calendar)
    }

    private var problem: String? {
        guard let picked else { return "Enter a valid date and time" }
        return SendSchedule.isSchedulable(picked) ? nil : "Pick a time in the future"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Pick date & time")
                .font(.system(size: 20))
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 24) {
                CalendarDatePicker(selected: day, calendar: calendar,
                                   earliest: calendar.startOfDay(for: Date())) { picked in
                    day = picked
                    dateText = dateField.string(from: picked)
                }
                // A typed date in another month shows that month.
                .id(calendar.dateComponents([.year, .month], from: day))
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Date", text: $dateText)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("scheduleSend.date")
                        .onChange(of: dateText) {
                            // A typed date moves the month to it.
                            if let typed = dateField.date(from: dateText) {
                                day = typed
                            }
                        }
                    TextField("Time", text: $timeText)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("scheduleSend.time")
                    if let problem {
                        Text(problem)
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("scheduleSend.problem")
                    }
                }
                .frame(width: 170)
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                Button("Schedule send") {
                    if let picked, problem == nil { schedule(picked) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
                .accessibilityIdentifier("scheduleSend.confirm")
            }
        }
        .padding(24)
        // White as the other overlays (#368).
        .background(Color.mailContent)
    }
}
