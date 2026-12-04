import SwiftUI

/// A label chip in the reading pane's header, as Gmail web draws it: two
/// zones. The name searches for every conversation with the label (tooltip
/// "Search for all messages with label …"); the "x" on the right removes
/// it; each segment darkens on its own under the pointer. Each zone is a
/// button of its own, so keyboard focus and VoiceOver reach both ("Search
/// label X", "Remove label X").
///
/// `colors` nil draws the plain chip (Gmail's own labels and categories,
/// Muted); `search` nil leaves the name as plain text (Muted has no search).
struct SplitLabelChip: View {
    let name: String
    let colors: LabelColors?
    let fontSize: CGFloat
    let removeHelp: String
    var identifier: String?
    let search: (() -> Void)?
    let remove: () -> Void
    @State private var hoveringRemove = false
    @State private var hoveringName = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mailAccent) private var accent

    var body: some View {
        let metrics = LabelChipMetrics(fontSize: Double(fontSize))
        let shape = RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .continuous)
        let style = colors.map {
            LabelPillStyle.resolve($0, appearance: .init(colorScheme), surface: .content,
                                   selectionFill: accent.paintsSelection ? accent.custom : nil)
        }
        let height = CGFloat(metrics.height)
        let padding = CGFloat(metrics.horizontalPadding)
        HStack(spacing: 0) {
            nameZone(height: height, padding: padding)
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .padding(.leading, 4)
                    .padding(.trailing, padding)
                    .frame(minHeight: height)
                    // Gmail darkens only the x's segment under the pointer.
                    .background(hoveringRemove ? Color.primary.opacity(0.14) : .clear)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringRemove = $0 }
            .pmPointingHandCursor()
            .help(removeHelp)
            .accessibilityLabel("Remove label \(name)")
            .accessibilityIdentifier(identifier.map { "labelChip.remove.\($0)" } ?? "")
        }
        .foregroundStyle(style.map { Color($0.text) } ?? Color.secondary)
        .background(style.map { Color($0.fill) } ?? Color.secondary.opacity(0.1), in: shape)
        .clipShape(shape)
        .overlay {
            if let style, style.needsBorder {
                shape.strokeBorder(Color(style.border), lineWidth: 1)
            }
        }
    }

    @ViewBuilder
    private func nameZone(height: CGFloat, padding: CGFloat) -> some View {
        let text = Text(name)
            .font(.system(size: fontSize, weight: .medium))
            .lineLimit(1)
            .padding(.leading, padding)
            .frame(minHeight: height)
        if let search {
            Button(action: search) {
                text
                    // Same darkening as the x, on the name's own segment.
                    .background(hoveringName ? Color.primary.opacity(0.14) : .clear)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringName = $0 }
            .pmPointingHandCursor()
            .help(LabelChipSearch.help(name: name))
            .accessibilityLabel("Search label \(name)")
            .accessibilityIdentifier(identifier.map { "labelChip.search.\($0)" } ?? "")
        } else {
            text
        }
    }
}
