import SwiftUI

/// A time chip of the event editor, as Google Calendar's in Gmail on the
/// web: a click makes the chip a field you can type in ("9:10", "910") and
/// opens a popover list under it, about five rows high and scrolling, already
/// on the selected time, which is highlighted; the mouse highlights the
/// others. Up and Down move in the list, Return takes the time (typed or
/// highlighted), Esc closes the list and gives the old time back. Leaving
/// the field takes a typed time too; text that is not a time puts the old
/// time back. The rules (format, parsing, first row) are in
/// `CalendarTimeChoices`; the editor says what a time does to the draft.
struct CalendarTimeChip: View {
    let time: Date
    /// The times offered, in order.
    let rows: [Date]
    /// "(1 hr)" next to a row, for the end list; nil for the start list.
    var length: ((Date) -> String)? = nil
    let calendar: Calendar
    /// A typed text as a time, nil when it is not one.
    let parse: (String) -> Date?
    let onCommit: (Date) -> Void
    let identifier: String
    let help: String

    @State private var text = ""
    @State private var open = false
    @State private var highlighted: Int?
    /// Set by the arrow keys only: a hover must not scroll the list.
    @State private var keyTarget: Int?
    @FocusState private var focused: Bool

    private let use24Hour = CalendarTimeChoices.macUses24Hour
    private let rowHeight: CGFloat = 26

    private func clock(_ date: Date) -> String {
        CalendarTimeChoices.clock(date, calendar: calendar, use24Hour: use24Hour)
    }

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .focused($focused)
            .frame(width: use24Hour ? 44 : 66)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            .onAppear { text = clock(time) }
            .onChange(of: time) { if !focused { text = clock(time) } }
            .onChange(of: focused) {
                if focused {
                    highlighted = CalendarTimeChoices.scrollIndex(selected: time, in: rows)
                    open = true
                } else if !open {
                    accept()
                }
            }
            .onChange(of: open) { if !open { accept() } }
            .onSubmit { open = false; accept() }
            .onKeyPress(.downArrow) { move(1) }
            .onKeyPress(.upArrow) { move(-1) }
            .onKeyPress(.escape) {
                guard open else { return .ignored }
                text = clock(time)
                open = false
                return .handled
            }
            .popover(isPresented: $open, arrowEdge: .bottom) { list }
            .help(help)
            .accessibilityIdentifier(identifier)
    }

    /// Takes the text as the time, or puts the old time back.
    private func accept() {
        if let picked = parse(text) {
            if picked != time { onCommit(picked) }
            text = clock(picked)
        } else {
            text = clock(time)
        }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        let from = highlighted ?? CalendarTimeChoices.scrollIndex(selected: time, in: rows) ?? 0
        let next = min(max(from + step, 0), rows.count - 1)
        highlighted = next
        keyTarget = next
        text = clock(rows[next])
        open = true
        return .handled
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows.indices, id: \.self) { index in
                        row(index)
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(width: length == nil ? (use24Hour ? 84 : 104) : 190, height: rowHeight * 5 + 8)
            .onAppear {
                if let first = CalendarTimeChoices.scrollIndex(selected: time, in: rows) {
                    proxy.scrollTo(first, anchor: .center)
                }
            }
            .onChange(of: keyTarget) {
                if let keyTarget { proxy.scrollTo(keyTarget) }
            }
        }
    }

    private func row(_ index: Int) -> some View {
        let value = rows[index]
        let selected = value == time
        let label = length.map { "\(clock(value)) \($0(value))" } ?? clock(value)
        return Button {
            text = clock(value)
            open = false
        } label: {
            Text(label)
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .frame(height: rowHeight)
                .background(rowFill(selected: selected, highlighted: highlighted == index))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { highlighted = index } }
        .id(index)
        .accessibilityLabel(label)
        .accessibilityValue(selected ? "selected" : "")
        .accessibilityIdentifier("calendarTimeRow")
    }

    private func rowFill(selected: Bool, highlighted: Bool) -> Color {
        if selected { return Color.accentColor.opacity(highlighted ? 0.3 : 0.2) }
        return highlighted ? Color.secondary.opacity(0.15) : .clear
    }
}
