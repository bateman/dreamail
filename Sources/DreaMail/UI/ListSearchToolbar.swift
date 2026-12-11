import SwiftUI
import AppKit

/// The search field as a toolbar item of the list column: right of the view's
/// icon and title, with the results panel under it. A real toolbar item, so it
/// takes the mouse like any other. Applied to every list column (Inbox,
/// labels, saved views, All accounts, Scheduled, Outbox).
///
/// Not `.searchable`: programmatic focus is needed (`/`, ⌘F). The text field
/// is an AppKit `NSTextField`: `@FocusState` set from outside does not reach a
/// view hosted in a toolbar item (UI run: `/` focused nothing), while a mouse
/// click does. `/` and the icon strip's search button focus it by calling
/// `makeFirstResponder` on a token bump (`store.searchFocusToken`) or, when the
/// list was not mounted, when the field attaches to its window
/// (`store.searchFocusPending`).
///
/// The item is flexible (`ListHeaderLayout`: ideal 260 pt, 140-380 pt), and
/// bounded by the list column: a `.principal` item is sized to its ideal
/// width whatever the column's width, so the ideal is the room between the
/// field's left edge and the column's right edge (measured in AppKit,
/// `HorizontalEdgeReader`, in screen coordinates). The field shrinks with
/// the column and never crosses into the reading pane. Hidden is decided by
/// the column's own width only (`ListHeaderLayout.fieldWidths`): with #130
/// the field never showed on the owner's Mac, for a cause not reproduced, and
/// no measurement of the field itself may hide it. Its left edge is read on
/// the item's box, mounted while the field is hidden, so it is re-measured. `ListSearchFieldUITests`
/// measures its width and the toolbar's items at the window's minimum size,
/// against the list/pane divider, and with the window moved off the origin.
/// While a conversation fills the window (full-window style, centre peek)
/// the field is disabled: it must not take focus behind the peek's card
/// (`/` leaves the conversation first).
///
/// `trailingButtons` (the window's pane toggle and focus button, with the
/// list only): `.automatic` items of this column's toolbar go to the
/// window's trailing end when the list is the only column (where the field
/// itself went as `.automatic`), while the same buttons declared on the
/// window's root toolbar sat between the title and the field.
struct ListSearchToolbar<TrailingButtons: View>: ViewModifier {
    var trailingButtons: TrailingButtons? = nil
    /// Three panes: the field reaches the list column's end (up to
    /// `ListHeaderLayout.fieldFillMaxWidth`) and follows its width. With the
    /// list only, the pane buttons share the row: the usual widths.
    var fillsColumn = false
    /// Room the buttons after the field take inside the column
    /// (`ListHeaderLayout.trailingReserve`).
    var trailingReserve: CGFloat = 0
    @Environment(MailStore.self) private var store
    /// Screen x of the field's edges and of the list column's edges.
    @State private var fieldMinX: CGFloat?
    @State private var fieldMaxX: CGFloat?
    @State private var columnMinX: CGFloat?
    @State private var columnMaxX: CGFloat?
    /// The last `widths.hidden` (hysteresis input, see `ListHeaderLayout.showHysteresis`).
    @State private var fieldHidden = false

    func body(content: Content) -> some View {
        let widths = ListHeaderLayout.fieldWidths(fieldMinX: fieldMinX, columnMinX: columnMinX,
                                                  columnMaxX: columnMaxX, fillsColumn: fillsColumn,
                                                  trailingReserve: trailingReserve,
                                                  wasHidden: fieldHidden)
        content
            .background(HorizontalEdgeReader(edge: .leading, inScreen: true) { if columnMinX != $0 { columnMinX = $0 } }
                .accessibilityHidden(true))
            .background(HorizontalEdgeReader(inScreen: true) { if columnMaxX != $0 { columnMaxX = $0 } }
                .accessibilityHidden(true))
            // `.principal` + `.editor` role: the item sits in the column's title
            // region, after the title, above the list column. `.navigation`
            // pins to the window's leading edge on macOS 26 (over the sidebar),
            // `.automatic` to the trailing end of the window when the list is
            // the only column.
            .toolbarRole(.editor)
            .onChange(of: widths.hidden) { _, hidden in fieldHidden = hidden }
            .toolbar {
                // Shared glass hidden (macOS 26): the field is the one rounded
                // box, not a box inside the system capsule.
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        // No room left of the column's edge (below the minimum):
                        // no field at all, not one across the divider. Hiding
                        // it in place was not enough: the box kept its content
                        // width (CI: 33 pt) and stayed exposed.
                        // 1 pt, not 0: the item keeps a view in the toolbar, so
                        // its left edge is still measured (as the root
                        // toolbar's blank item in ContentView).
                        if widths.hidden {
                            Color.clear.frame(width: 1, height: 1)
                        } else {
                            ToolbarSearchField(
                                text: Bindable(store).searchText,
                                inline: store.searchActive ? store.searchCompletion.inline : "",
                                focusToken: store.searchFocusToken,
                                pendingFocus: { store.searchFocusPending && store.searchFocusStillWanted },
                                onFocusChange: { focused in
                                    // Drive the results panel from the field's focus. Blur
                                    // is deferred (see noteSearchFocused) so a click on a
                                    // result row can land before the panel is torn down.
                                    if focused { store.searchFocusPending = false }
                                    store.noteSearchFocused(focused)
                                },
                                onTab: { caret in
                                    // Tab takes the grey completion, as Gmail; with
                                    // none shown it moves the focus as before.
                                    let completion = store.searchCompletion
                                    guard store.searchActive, !completion.inline.isEmpty,
                                          caret >= store.searchText.utf16.count,
                                          let first = completion.suggestions.first else { return nil }
                                    return SearchCompletion.accept(first, in: store.searchText, caret: caret).text
                                },
                                onSubmit: {
                                    // Fallback path — with the dropdown open, Enter is handled
                                    // by the key monitor and routed to the panel instead.
                                    store.commitSearch(store.searchText)
                                    store.dismissSearchPanel()
                                    NSApp.keyWindow?.makeFirstResponder(nil)
                                    if store.selectedThreadId == nil { store.moveSelection(1) }
                                })
                            .frame(minWidth: widths.min, idealWidth: widths.ideal, maxWidth: widths.max)
                            .layoutPriority(1)
                            .disabled(store.threadFocusMode)
                            .help("Search — from: to: subject: label: has:attachment is:unread is:starred after: before:")
                            // One element for the whole field box (its children keep their own).
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("listSearchBox")
                            // Unmounted while focused (layout switch): end the
                            // search-active state, or the key monitor keeps swallowing
                            // arrows and Enter.
                            .onDisappear { store.dismissSearchPanel() }
                        }
                    }
                    // On the box, not the field: still mounted (and still
                    // reporting) while the field is hidden. Measured only on
                    // the field, a hidden field kept its last left edge for
                    // good, so one bad first value hid it for good.
                    .background(HorizontalEdgeReader(edge: .leading, inScreen: true) { if fieldMinX != $0 { fieldMinX = $0 } }
                        .accessibilityHidden(true))
                    .background(HorizontalEdgeReader(inScreen: true) { if fieldMaxX != $0 { fieldMaxX = $0 } }
                        .accessibilityHidden(true))
                }
                .pmHideSharedBackground()
                if let trailingButtons {
                    ToolbarItemGroup(placement: .automatic) { trailingButtons }
                }
            }
            // Command-K-style panel, floated over the top of the list column
            // under the field, at the column's leading edge (the field's
            // side), never wider than the column.
            .overlay(alignment: .topLeading) {
                if store.searchActive {
                    // 600 pt, or as far as the field's right end where the
                    // field ends further out (Gmail's panel spans its box):
                    // at the default 1200-pt window it ended 17 pt short.
                    let reach = fieldMaxX.flatMap { end in columnMinX.map { end - $0 - 10 } } ?? 0
                    SearchResultsPanel()
                        .frame(maxWidth: max(600, reach), alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.top, 6)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("searchResultsPanel")
                        // Snappy fade in place — no slide-in; this app is fast.
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.06), value: store.searchActive)
    }
}

/// Same look as `SearchField` (magnifier, clear button, accent ring when
/// focused), around an AppKit text field that reports focus.
private struct ToolbarSearchField: View {
    @Binding var text: String
    /// Grey completion after the caret (`SearchCompletion.Result.inline`).
    let inline: String
    let focusToken: Int
    let pendingFocus: () -> Bool
    let onFocusChange: (Bool) -> Void
    let onTab: (Int) -> String?
    let onSubmit: () -> Void
    @State private var focused = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            SearchAppKitField(text: $text, focusToken: focusToken, pendingFocus: pendingFocus,
                              onFocusChange: { isFocused in
                                  focused = isFocused
                                  onFocusChange(isFocused)
                              },
                              onTab: onTab,
                              onSubmit: onSubmit)
            .overlay(alignment: .leading) {
                if !inline.isEmpty { inlineCompletion }
            }
            .clipped()
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        // Hit expands; layout stays icon-sized so the field doesn't jump.
                        .pmHitTarget(extra: 8)
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityLabel("Clear")
                .help("Clear")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, focused ? 7 : 5)
        .background(Color.primary.opacity(focused ? 0.09 : 0.06),
                    in: RoundedRectangle(cornerRadius: PMRadius.sm))
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: PMRadius.sm)
                    .strokeBorder(.accentForeground.opacity(0.7), lineWidth: 1.5)
            }
        }
        .animation(.easeOut(duration: 0.08), value: focused)
    }

    /// The typed text, invisible, then the rest in grey and a "tab" key, at
    /// the field's own font and inset so the grey text follows the caret.
    /// shortcut: misplaced once the text is wider than the field (it
    /// scrolls); measure the field editor if that matters.
    private var inlineCompletion: some View {
        HStack(spacing: 5) {
            Text("\(Text(text).foregroundColor(.clear))\(Text(inline).foregroundColor(.secondary))")
                .font(Font(NSFont.preferredFont(forTextStyle: .body)))
                .lineLimit(1)
            Text("tab")
                .font(.system(size: 9.5, weight: .medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.secondary.opacity(0.5)))
                .fixedSize()
        }
        .padding(.leading, 2)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(inline)
        .accessibilityIdentifier("searchInlineCompletion")
    }
}

/// `NSTextField` that reports when it takes and loses the keyboard, and when
/// it joins a window (for a focus request made before it existed).
final class SearchNSTextField: NSTextField {
    var onFocusChange: ((Bool) -> Void)?
    var onMoveToWindow: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocusChange?(false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { onMoveToWindow?() }
    }
}

private struct SearchAppKitField: NSViewRepresentable {
    @Binding var text: String
    let focusToken: Int
    let pendingFocus: () -> Bool
    let onFocusChange: (Bool) -> Void
    /// Tab at this caret (UTF-16): the text to put in, or nil to let Tab
    /// move the focus.
    let onTab: (Int) -> String?
    let onSubmit: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> SearchNSTextField {
        let field = SearchNSTextField()
        field.placeholderString = "Search"
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.preferredFont(forTextStyle: .body)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let coordinator = context.coordinator
        field.onFocusChange = { [weak coordinator] focused in coordinator?.parent.onFocusChange(focused) }
        field.onMoveToWindow = { [weak coordinator, weak field] in
            guard let field, let coordinator, coordinator.parent.pendingFocus() else { return }
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
        coordinator.lastToken = focusToken
        return field
    }

    func updateNSView(_ field: SearchNSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.isEnabled = isEnabled
        if context.coordinator.lastToken != focusToken {
            context.coordinator.lastToken = focusToken
            DispatchQueue.main.async {
                if field.isEnabled { field.window?.makeFirstResponder(field) }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchAppKitField
        var lastToken = 0
        init(_ parent: SearchAppKitField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView,
                     doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.insertTab(_:)),
               let accepted = parent.onTab(textView.selectedRange().location) {
                textView.string = accepted
                textView.setSelectedRange(NSRange(location: (accepted as NSString).length, length: 0))
                parent.text = accepted
                return true
            }
            return false
        }
    }
}
