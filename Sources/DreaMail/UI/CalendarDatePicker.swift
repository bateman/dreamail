import SwiftUI

/// The panel header's date picker, as Gmail's side panel: a month grid in a
/// popover. The title with `<` `>` changes month; weekday initials start on
/// the user's first weekday; days of the adjacent months are grey; the day
/// on screen is filled and today is ringed. A click on a day picks it;
/// Escape closes the popover (NSPopover's own). Every day is a button with
/// its full date as label, so VoiceOver reads and picks it too. No own key
/// handling: XCUITest does not deliver keys to the popover's window, so it
/// could not be tested in CI (arrow-key navigation is deferred).
struct CalendarDatePicker: View {
    /// The day the panel shows.
    let selected: Date
    let calendar: Calendar
    /// Days before it are grey and cannot be picked (Schedule send).
    var earliest: Date?
    let onPick: (Date) -> Void

    @State private var month: Date

    init(selected: Date, calendar: Calendar, earliest: Date? = nil, onPick: @escaping (Date) -> Void) {
        self.selected = selected
        self.calendar = calendar
        self.earliest = earliest
        self.onPick = onPick
        _month = State(initialValue: selected)
    }

    private static let cell: CGFloat = 28

    var body: some View {
        let weeks = CalendarMonthGrid.weeks(containing: month, calendar: calendar)
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Text(CalendarMonthGrid.title(of: month, calendar: calendar))
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("calendarPickerMonth")
                Spacer(minLength: 4)
                monthButton(-1, "Previous month", "chevron.left", "calendarPickerPreviousMonth")
                monthButton(1, "Next month", "chevron.right", "calendarPickerNextMonth")
            }
            HStack(spacing: 0) {
                ForEach(Array(CalendarMonthGrid.weekdayInitials(calendar: calendar).enumerated()),
                        id: \.offset) { _, initial in
                    Text(initial)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: Self.cell)
                }
            }
            .accessibilityHidden(true)
            VStack(spacing: 2) {
                ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                    HStack(spacing: 0) {
                        ForEach(week, id: \.start) { dayCell($0) }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Choose a day")
            .accessibilityIdentifier("calendarPickerGrid")
        }
        .padding(12)
        .frame(width: Self.cell * 7 + 24)
    }

    private func monthButton(_ step: Int, _ label: String, _ symbol: String,
                             _ id: String) -> some View {
        Button {
            month = CalendarMonthGrid.month(step, from: month, calendar: calendar)
        } label: {
            Label(LocalizedStringKey(label), systemImage: symbol)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help(LocalizedStringKey(label))
        .accessibilityIdentifier(id)
    }

    private func dayCell(_ cell: CalendarMonthGrid.Cell) -> some View {
        let isSelected = calendar.isDate(cell.start, inSameDayAs: selected)
        let isToday = calendar.isDateInToday(cell.start)
        let isPast = earliest.map { cell.start < calendar.startOfDay(for: $0) } ?? false
        var label = CalendarMonthGrid.fullDate(cell.start, calendar: calendar)
        if isToday { label += ", " + String(localized: "today") }
        return Button { onPick(cell.start) } label: {
            Text("\(calendar.component(.day, from: cell.start))")
                .font(.system(size: 12, weight: isToday || isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.white
                                 : isToday ? Color.accentColor
                                 : cell.inMonth && !isPast ? Color.primary : Color.secondary.opacity(0.6))
                .frame(width: Self.cell, height: Self.cell)
                .background {
                    if isSelected {
                        Circle().fill(Color.accentColor)
                    } else if isToday {
                        Circle().strokeBorder(Color.accentColor, lineWidth: 1)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isPast)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("calendarPickerDay.\(CalendarMonthGrid.key(cell.start, calendar: calendar))")
    }
}
