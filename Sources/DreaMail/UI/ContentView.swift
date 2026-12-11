import Quartz
import SwiftUI
import UniformTypeIdentifiers

/// Global frame of the reading-pane column — used to pin inline compose.
private struct ReadingPaneFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next.width > 1 { value = next }
    }
}

/// Global frame of the compose overlay host (window content).
private struct ComposeHostFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next.width > 1 { value = next }
    }
}

struct ContentView: View {
    @Environment(MailStore.self) var store
    /// `@Environment` has no projected value, so sheets and controls that need
    /// two-way access to the store go through this instead of `$store`.
    private var bound: Bindable<MailStore> { Bindable(store) }
    /// Extracted from the draft-delete `.alert`: an inline get/set Binding
    /// there pushes the modifier chain past the type checker's time limit.
    private var confirmingDraftDeleteShown: Binding<Bool> {
        Binding(
            get: { store.confirmingDraftDelete != nil },
            set: { if !$0 { store.confirmingDraftDelete = nil } }
        )
    }
    // No `ListFocusState` observation here. ObservableObject invalidation is
    // per object, so observing it re-ran this whole body — the root
    // GeometryReader, toolbar, and detail pane — on every ↓ / j. The
    // open-policy `onChange` lives in `ListFocusObserver` (an invisible
    // child), and the two bits of body state that depend on focus arrive as
    // `focusFacts`, which only changes when one of those bits flips.
    @State private var focusFacts = ListFocusFacts()
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var keyMonitor: Any?
    /// Toolbar bridge for the split-compose conversation column.
    @State private var splitToolbarModel = ThreadToolbarModel()
    @State private var layoutMode: MailLayoutMode = .list
    // Persisted so the layout survives relaunch, like the sidebar state.
    @AppStorage("readingPaneHidden") private var readingPaneHidden = false
    // Gmail-style (default): the conversation shows in a reading pane
    // beside the list. Settings → Appearance can switch to full-window or
    // the centered card.
    @AppStorage(ThreadOpenStyle.storageKey) private var threadOpenStyleRaw =
        ThreadOpenStyle.defaultStyle.rawValue
    // Sidebar starts collapsed to its icon strip; ← collapses it, → expands
    // it (persisted).
    @AppStorage("sidebarHidden") private var sidebarHidden = true
    /// "More" and the order of the system views, shared by the full sidebar
    /// and its collapsed icon strip.
    @State private var sidebarDisclosure = SidebarDisclosureModel()
    /// Measured frames for PreferenceKey-aligned inline compose.
    @State private var readingPaneFrame: CGRect = .zero
    @State private var composeHostFrame: CGRect = .zero
    @State private var detailSelectionTask: Task<Void, Never>?
    /// Last browse keyDown's auto-repeat flag — single presses open at 0 ms;
    /// held-key repeats coalesce via `DetailOpenPolicy.keyRepeatSettleNanoseconds`.
    @State private var browseKeyIsRepeat = false
    /// Width the Ask AI panel currently claims (0 when hidden). The compose
    /// overlay is window-trailing, so it shifts left by this much.
    @State private var askAIPanelWidth: CGFloat = 0
    // Calendar side panel (DEC-111, behind DREAMAIL_CALENDAR). Open/closed
    // and the chosen width persist; where it sits is decided on opening
    // (`CalendarPanelLayout`) and kept here.
    @AppStorage(CalendarPanelLayout.shownKey) private var calendarShown = false
    @AppStorage(CalendarPanelLayout.widthKey) private var calendarStoredWidth =
        Double(CalendarPanelLayout.defaultWidth)
    @State private var calendarPlacement: CalendarPanelLayout.Placement?
    /// The column the panel sits in, and the mailbox host, as last measured.
    @State private var calendarColumnWidth: CGFloat = 0
    @State private var calendarHostWidth: CGFloat = 0
    /// While the panel's edge is dragged: the width at the start, and now.
    @State private var calendarDrag: (start: CGFloat, width: CGFloat)?
    /// True for a moment after the panel moved divider 1, while the columns
    /// settle: no switch to overlay from a half-updated measurement.
    @State private var calendarSettling = false
    @State private var calendarSettleGeneration = 0
    /// UI tests only: the numbers the last opening decided from.
    @State private var calendarProbe = ""
    /// A switch to overlay waits for the mouse to come up.
    @State private var calendarOverlayCheckPending = false
    @State private var splitColumns = SplitColumns()
    @State private var showDefaultMailPrompt = false
    @State private var settingDefaultMail = false

    /// Whether a sidebar is on screen: not collapsed, not replaced by the
    /// split compose or by a full-window conversation (the center peek keeps
    /// the list layout underneath).
    private var sidebarOnScreen: Bool {
        !sidebarHidden && sidebarSlotShown
    }

    /// Whether the collapsed sidebar (the icon strip) is on screen: where the
    /// full one would be.
    private var sidebarStripOnScreen: Bool {
        sidebarHidden && sidebarSlotShown
    }

    /// Where a sidebar, full or collapsed, has room: not replaced by the
    /// split compose or by a full-window conversation (the center peek keeps
    /// the list layout underneath).
    private var sidebarSlotShown: Bool {
        guard !splitComposeActive else { return false }
        return layoutMode != .threadFocus || centerPeekThreads
    }

    /// Gmail's `/` (and the strip's search icon): focus the search field in
    /// the list column's toolbar. It always reaches search: with a
    /// conversation filling the window (full-window style, centre peek) or
    /// open in the compact layout there is no list to focus, so the
    /// conversation is left first, as Esc does, and the field focuses when the
    /// list mounts (`searchFocusPending`).
    private func revealSearch() {
        if store.threadFocusMode {
            store.threadFocusMode = false
        } else if layoutMode == .compactDetail {
            store.clearSelection()
        }
        store.focusSearch()
    }

    private var fullWindowThreads: Bool {
        // Center peek shares the whole open/close flow with full-window
        // (threadFocusMode, Esc ladder, compose placement) — only the
        // rendering differs (overlay card instead of a takeover).
        ThreadOpenStyle.resolved(storedRaw: threadOpenStyleRaw) != .readingPane
    }

    private var centerPeekThreads: Bool {
        ThreadOpenStyle.resolved(storedRaw: threadOpenStyleRaw) == .centerPeek
    }

    /// What "the reading pane is hidden" means for compose placement and
    /// inline-compose promotion. In full-window style the pane is the focus
    /// view itself: visible while a conversation is open, hidden on the list.
    private var effectivePaneHidden: Bool {
        MailLayout.paneHiddenForCompose(
            fullWindowThreads: fullWindowThreads,
            readingPaneHidden: readingPaneHidden,
            threadFocus: store.threadFocusMode)
    }

    /// Conversations open full window (thread focus) when there is no pane
    /// to show them in: full-window style, or a pane the user hid. Opening
    /// never changes `readingPaneHidden`; only its button / ⌥⌘0 does.
    private var opensFullWindow: Bool {
        MailLayout.opensFullWindow(fullWindowThreads: fullWindowThreads,
                                   readingPaneHidden: readingPaneHidden)
    }

    /// Sidebar collapse driven by ←/→ (and the native toolbar toggle).
    /// `hidden` is the split view's "sidebar collapsed" value for the
    /// current column count (.detailOnly for 2, .doubleColumn for 3).
    private func splitVisibility(whenHidden hidden: NavigationSplitViewVisibility)
        -> Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { sidebarHidden ? hidden : .all },
            set: { sidebarHidden = ($0 != .all) }
        )
    }

    // `body` is split into stages (baseLayout → interactionLayer → body):
    // as one modifier chain the type checker times out on the expression
    // ("unable to type-check this expression in reasonable time").
    private var baseLayout: some View {
        GeometryReader { proxy in
            // Compact mode swaps list ↔ detail on whether a conversation is
            // actually OPEN — the quiet auto-highlight of the top row is a
            // selection without an open, and must keep showing the list.
            // Ask AI takes width from the mailbox, so the layout mode must be
            // derived from what is left — otherwise a window that is wide
            // enough only with the panel closed keeps a three-pane layout it
            // can no longer fit.
            let askAIVisible = AskAILayout.showsPanel(
                hostWidth: proxy.size.width,
                enabled: store.showAskAI && AIFeatures.isEnabled)
            let panelWidth = askAIVisible
                ? AskAILayout.panelWidth(hostWidth: proxy.size.width) : 0
            let mode = MailLayout.mode(
                width: MailLayout.modeWidth(host: proxy.size.width, askAIPanel: panelWidth,
                                            stripShown: sidebarStripOnScreen),
                readingPaneHidden: readingPaneHidden,
                hasSelection: store.openedThreadId != nil,
                threadFocus: store.threadFocusMode,
                fullWindowThreads: fullWindowThreads)
            // Center peek keeps the list layout mounted underneath (stable
            // view identity — no list teardown on open/close) and floats the
            // conversation card in an overlay instead of switching layouts.
            let peekOpen = centerPeekThreads && mode == .threadFocus
            HStack(spacing: 0) {
                Group {
                    if splitComposeActive {
                        // The compose card fills the last column: the
                        // conversation and the card leave the open Calendar
                        // panel its width at the trailing side, where it
                        // overlays.
                        calendarColumn(
                            splitComposeLayout(hostWidth: proxy.size.width - panelWidth - calendarInset)
                                .padding(.trailing, calendarInset))
                    } else {
                        mailboxLayout(peekOpen ? .list : mode)
                            .overlay {
                                if peekOpen { centerPeekOverlay }
                            }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Compose pins itself to this host, so the frame must exclude
                // the panel or a floating card would sit under it.
                .background(
                    GeometryReader { host in
                        Color.clear.preference(
                            key: ComposeHostFrameKey.self,
                            value: host.frame(in: .global))
                    }
                )
                if askAIVisible {
                    // Reserve the panel's width without animation: animating
                    // the mail column's width re-lays out every WKWebView in
                    // the open conversation each frame, which reads as a
                    // freeze. The content snaps once; only the panel slides.
                    Color.clear.frame(width: panelWidth)
                }
            }
            .overlay(alignment: .trailing) {
                ZStack(alignment: .trailing) {
                    if askAIVisible {
                        HStack(spacing: 0) {
                            Divider()
                            AskAIPanelView(
                                controller: store.askAIControllerCreatingIfNeeded())
                        }
                        .frame(width: panelWidth)
                        .transition(.move(edge: .trailing))
                    }
                }
                // Scoped here, not on the outer HStack, so the slide never
                // animates the mailbox/detail layout.
                .animation(.easeOut(duration: 0.18), value: askAIVisible)
            }
            .onAppear {
                layoutMode = mode
                askAIPanelWidth = panelWidth
                calendarHostWidth = proxy.size.width
            }
            .onChange(of: mode) { layoutMode = mode }
            .onChange(of: panelWidth) { askAIPanelWidth = panelWidth }
            .onChange(of: proxy.size.width) { calendarHostResized(proxy.size.width) }
        }
    }

    /// List focus moved (runs from `ListFocusObserver`, not from this body —
    /// see `focusFacts`). Consumes the one-shot selection intent and applies
    /// the open policy.
    private func handleListFocusChange() {
        let intent = store.consumeSelectionIntent()
        // Focus mode requires a conversation; drop it when selection clears.
        if store.selectedThreadId == nil {
            store.threadFocusMode = false
            detailSelectionTask?.cancel()
        }
        guard let selectedId = store.selectedThreadId else { return }
        // Auto-highlight of the top row (Superhuman default): selection
        // only — never opens the conversation.
        if intent == .quiet { return }
        if intent == .browse {
            // Hidden-pane browsing is highlight-only. Ask AI is too:
            // opening in compact width replaces the thread list, so ↓
            // would jump to the next email instead of letting the user
            // keep scrolling. Enter / click still open.
            if DetailOpenPolicy.browseOpensDetail(
                paneHidden: effectivePaneHidden,
                askAIVisible: askAIPanelWidth > 0) {
                if DetailOpenPolicy.opensImmediately(
                    openedThreadId: store.openedThreadId,
                    listedIds: store.threads.lazy.map(\.id)) {
                    // Auto-advance after trash/archive: the opened row is
                    // gone, so debouncing would blank and rebuild the pane.
                    detailSelectionTask?.cancel()
                    store.openDetail(selectedId)
                } else {
                    scheduleDetailSelection(selectedId)
                }
            }
        } else {
            openClickedThread(selectedId, intent: intent)
        }
    }

    private var interactionLayer: some View {
        baseLayout
        .onPreferenceChange(ReadingPaneFrameKey.self) { frame in
            readingPaneFrame = frame
            // Pathological short panes: float compose instead of a 0-height dock.
            store.demoteInlineComposeIfPaneTooShort(paneHeight: frame.height)
        }
        .onPreferenceChange(ComposeHostFrameKey.self) { composeHostFrame = $0 }
        // Search lives in the list column's top bar (ListSearchToolbar).
        // Typing only feeds the dropdown preview; the list follows
        // committedSearch. Clearing the field also clears an active search.
        .onChange(of: store.searchText) {
            if store.searchText.isEmpty, !store.committedSearch.isEmpty {
                store.committedSearch = ""
                store.reloadThreads()
            }
        }
        // A clicked (not keyboard-browsed) selection reopens the reading pane.
        // Clicking a pure draft skips the pane entirely and hops straight
        // into compose at the bottom.
        // Selection changes publish only through ListFocusState, so the
        // observer child is the trigger that consumes the one-shot
        // selection intent.
        .background {
            ListFocusObserver(facts: $focusFacts, onFocusChange: handleListFocusChange)
        }
        // A click on the row that is already selected (e.g. the pre-highlighted
        // top row) produces no selection change — open it via this token.
        .onChange(of: store.openSelectedToken) {
            guard let selectedId = store.selectedThreadId else { return }
            openClickedThread(selectedId)
        }
        // Another conversation opened (or the open one closed): an inline
        // reply to the one left keeps working as a floating card.
        .onChange(of: store.openedThreadId) {
            store.promoteInlineComposeIfNeeded(
                openThreadId: store.openedThreadId,
                readingPaneHidden: effectivePaneHidden)
        }
        .onChange(of: readingPaneHidden) {
            // Full-window style ignores the reading-pane flag entirely; the
            // focus-mode onChange below owns compose placement there.
            guard !fullWindowThreads else { return }
            store.readingPaneHiddenForCompose = readingPaneHidden
            store.promoteInlineComposeIfNeeded(
                openThreadId: store.openedThreadId,
                readingPaneHidden: readingPaneHidden)
            if readingPaneHidden { store.threadFocusMode = false }
            else {
                // Showing the pane from the full-window view puts the open
                // conversation into it.
                store.threadFocusMode = false
                if let selected = store.selectedThreadId {
                    detailSelectionTask?.cancel()
                    store.openDetail(selected)
                }
            }
        }
        .onChange(of: store.threadFocusMode) {
            guard opensFullWindow else { return }
            store.readingPaneHiddenForCompose = !store.threadFocusMode
            // Going back to the list with an inline reply open keeps the
            // draft as a floating card instead of tearing it down.
            store.promoteInlineComposeIfNeeded(
                openThreadId: store.openedThreadId,
                readingPaneHidden: !store.threadFocusMode)
            if store.threadFocusMode, let selected = store.selectedThreadId {
                detailSelectionTask?.cancel()
                store.openDetail(selected)
            }
        }
        .onChange(of: store.selectedView) {
            store.clearSelection()
            store.clearCheckedThreads()
            store.resetChips()
            // Sidebar click (or any selectedView write) should land on the
            // real mailbox, not keep a committed `/` search overlay. goTo
            // clears search first; this covers the List selection binding.
            // An account switch keeps it, whatever view it restores.
            let keepSearch = store.keepSearchFor == store.selectedView
            store.keepSearchFor = nil
            if !keepSearch, !store.searchText.isEmpty || !store.committedSearch.isEmpty {
                store.searchText = ""
                store.committedSearch = ""
            }
            store.reloadThreads()
        }
        .onChange(of: store.chips) { store.reloadThreadsDebounced() }
        .onAppear {
            store.readingPaneHiddenForCompose = effectivePaneHidden
            // No `openDetail(selectedThreadId)` here: an open conversation is
            // already in the store (`openedThreadId`), and a selection that
            // is only the quiet top-row highlight must stay closed. On macOS
            // 27 this view can appear after that highlight, and opening it
            // replaced the list with the newest conversation at launch.
            installKeyMonitor()
            // Don't let the search field start with keyboard focus —
            // it would swallow Esc/j/k until clicked away.
            DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
            considerDefaultMailPrompt()
        }
        .onChange(of: store.accounts.count) { _, _ in
            considerDefaultMailPrompt()
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            store.viewCommandHandler = nil
            detailSelectionTask?.cancel()
            detailSelectionTask = nil
        }
        // Refocusing the app lands with the top row selected (Superhuman-
        // style) when nothing else is — ↩ opens it without touching arrows.
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification)) { _ in
            store.autoSelectTopThread()
        }
        .toolbar {
            // Our own sidebar toggle: the system one (removed on the sidebar
            // column, `sidebarColumn`) has a fixed tooltip without ⌃⌘S.
            // Sidebar hidden, a conversation in place of the list (compact):
            // here, at the leading edge, right after the window buttons,
            // where the system toggle sits in that state. With the list
            // shown it is the list column's first item (`listColumnWithSearch`).
            // Sidebar shown: at the trailing edge of the sidebar column
            // (`sidebarColumn`); as a root item it went to the list column,
            // beside the view's title (owner's report after #232).
            if layoutMode == .compactDetail, sidebarHidden {
                // No shared capsule: it painted over the rail's top band
                // (TopBandSeamUITests).
                ToolbarItem(placement: .navigation) { sidebarToggleButton }
                    .pmHideSharedBackground()
            }
            // List only (no reading-pane column): the list column's toolbar
            // shows them instead, after the search field (`paneButtons`).
            // This root toolbar is never left empty: with no item in it, the
            // sidebar collapsed, the rail's top band was gone
            // (TopBandSeamUITests, CI runs 46166175036 to 46170718725). A
            // blank item without shared glass stays in every layout.
            // Not with three panes: there the field and the pane buttons
            // fill it, and the blank took the reading pane's first 36 pt on
            // macOS 27, where the empty pane's buttons then no longer fit.
            if layoutMode != .threePane {
                ToolbarItem { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                    .pmHideSharedBackground()
            }
            // Three panes: on the reading pane's column (`mailboxLayout`).
            if layoutMode != .list, layoutMode != .threePane {
                ToolbarItemGroup { paneButtons }
            }
        }
    }

    /// Same writer and animation as ⌃⌘S (View menu) and ←/→. The shortcut is
    /// bound by the menu item only; a second binding here would be ambiguous.
    ///
    /// The size of the system toggle it replaces, and of `CalendarPanelButton`:
    /// 44 x 52 pt. The toolbar adds 4 pt on each side of a plain button (CI:
    /// a 44 pt label came out 52 pt wide), so the label is 36 pt wide. No
    /// glass circle of its own: at rest the system toggle shows only its
    /// symbol on the title bar's band (TopBandSeamUITests failed on a painted
    /// circle). A default toolbar button with a `Label` came out 47 pt wide.
    /// macOS 27.2 no longer adds those 4 pt (the button came out 36 pt wide,
    /// the system toggle beside it 44; CI's 27.0.1 still adds them), so
    /// there the label carries them itself. 27.1 not measured.
    private var sidebarToggleButton: some View {
        let label = sidebarHidden ? "Show Sidebar" : "Hide Sidebar"
        return Button {
            withAnimation { sidebarHidden.toggle() }
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 17, weight: .regular))
                .frame(width: 36, height: 36)
                .padding(.horizontal, Self.sidebarToggleInset)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sidebarToggle")
        .accessibilityLabel(label)
        .help(label, shortcut: .sidebar)
    }

    private static var sidebarToggleInset: CGFloat {
        if #available(macOS 27.2, *) { return 4 }
        return 0
    }

    /// The window's pane toggle and focus button. With a reading pane
    /// they sit at the trailing end of its column. With the list only, as
    /// root items they came between the view's title and the search field,
    /// pushing the field right: there the list column's toolbar shows them
    /// after the field, at the window's trailing end (`ListSearchToolbar`).
    @ViewBuilder
    private var paneButtons: some View {
        // Full-window style has no reading pane to toggle.
        if !fullWindowThreads {
            Button {
                readingPaneHidden.toggle()
            } label: {
                Label(readingPaneHidden ? "Show Reading Pane" : "Hide Reading Pane",
                      systemImage: "sidebar.trailing")
            }
            .appShortcut(.readingPane)
            // Explicit labels: in one toolbar item both buttons were read
            // now and then as "Hide Reading Pane" (macOS 27, UI test).
            .accessibilityLabel(readingPaneHidden ? "Show Reading Pane" : "Hide Reading Pane")
            .help(readingPaneHidden ? "Show the reading pane" : "Hide the reading pane",
                  shortcut: .readingPane)
        }
        Button {
            guard store.selectedThreadId != nil else { return }
            store.threadFocusMode.toggle()
        } label: {
            Label(store.threadFocusMode ? "Exit Focus" : "Focus Conversation",
                  systemImage: store.threadFocusMode
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right")
        }
        .disabled(!focusFacts.hasSelection)
        .accessibilityLabel(store.threadFocusMode ? "Exit Focus" : "Focus Conversation")
        .help(store.threadFocusMode
              ? "Exit full-app conversation (esc or \(AppShortcut.focusConversation.glyphs))"
              : "Open conversation full-app (\(AppShortcut.focusConversation.glyphs))")
    }


    var body: some View {
        // The account rail sits outside the mailbox layout, so it stays
        // visible whatever the sidebar does, and the layout mode is derived
        // from the width that is left of it.
        HStack(spacing: 0) {
            AccountRail()
            if sidebarStripOnScreen {
                SidebarIconStrip()
                    // Under the center peek's backdrop, as the full
                    // sidebar is (`centerPeekOverlay`).
                    .overlay {
                        if centerPeekThreads, layoutMode == .threadFocus {
                            Color.black.opacity(CenterPeekLayout.backdropOpacity)
                                .contentShape(Rectangle())
                                .onTapGesture { store.threadFocusMode = false }
                        }
                    }
            }
            calendarLayer
        }
        // The Calendar toggle: the window's top-right corner, outside every
        // column's toolbar (DEC-111).
        .background {
            if CalendarFeatures.isEnabled || AIFeatures.isEnabled {
                CalendarTitlebarButton(store: store).accessibilityHidden(true)
            }
        }
        .environment(sidebarDisclosure)
        // "Deleted means gone" (DEC-019): a removed account's disclosure
        // state leaves memory with its defaults.
        .onChange(of: store.accounts.map(\.id)) { old, new in
            for id in Set(old).subtracting(new) { sidebarDisclosure.forget(accountId: id) }
        }
        .pmToolbarBackgroundHidden(layoutMode == .compactDetail)
        .overlay(alignment: .topLeading) {
            AccountRailTopBand(sidebarVisible: sidebarOnScreen, stripVisible: sidebarStripOnScreen,
                               sidebarCollapsed: sidebarHidden)
        }
        // The Chat panel (DEC-118 as changed on 3 December 2026): a card
        // docked like the compose card, left of a floating one; the compose
        // overlay below draws above it.
        .overlay(alignment: .bottomTrailing) {
            if ChatFeatures.isEnabled, ChatShell.shared.panelShown { chatPanel }
            if ContactsPanelShell.shared.panelShown { contactsPanel }
        }
        .onChange(of: ChatShell.shared.panelShown) { _, shown in
            if shown { ContactsPanelShell.shared.panelShown = false }
        }
        // Single ComposeView host for both floating and inline so presentation
        // flips keep editor state. Floating = bottom-trailing card; inline =
        // bottom of the reading-pane column (leading inset skips sidebar/list).
        .overlay(alignment: .bottomTrailing) {
            Group {
                if let request = store.composeRequest {
                    composeChrome(request)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.8),
                       value: store.composeRequest?.id)
            .animation(.spring(response: 0.28, dampingFraction: 0.85),
                       value: store.composeMinimized)
            .animation(.spring(response: 0.3, dampingFraction: 0.85),
                       value: store.composeRequest?.presentation)
            // Keep the card inside the mailbox column when Ask AI is open.
            .padding(.trailing, askAIPanelWidth + calendarComposeInset)
        }
        .animation(.easeOut(duration: 0.2), value: store.threadFocusMode)
        .animation(.easeOut(duration: 0.1), value: splitComposeActive)
        // Undo + notice toasts: bottom-leading. Notice is non-interactive so it
        // never covers clickable controls (draft card Continue/Discard sit
        // bottom-center/trailing); undo stays hit-testable for the Undo button.
        // Stacked in one overlay so both can appear without overlapping.
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 10) {
                if let notice = store.notice {
                    Text(notice)
                        .font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 22).padding(.vertical, 13)
                        .background(.regularMaterial, in: Capsule())
                        .shadow(radius: 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
                if let undo = store.undoAction {
                    HStack(spacing: 14) {
                        Text(undo.label)
                            .font(.system(size: 14, weight: .medium))
                        Button {
                            undo.undo()
                        } label: {
                            HStack(spacing: 6) {
                                Text("Undo")
                                // Rebindable single-key (default `z`); ⌘Z is also
                                // wired in the key monitor for the standard chord.
                                Text(store.keyBindings.displayKey(for: .undo))
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .opacity(0.75)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .help("Undo (\(store.keyBindings.displayKey(for: .undo)) or ⌘Z)")
                        .accessibilityIdentifier("undoToast.undo")
                    }
                    .padding(.horizontal, 22).padding(.vertical, 13)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(radius: 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.leading, 20 + AccountRail.width).padding(.bottom, 20)
        }
        // Presence only — not `undoAction?.id` — so rapid keyboard archive/
        // trash updates the label in place instead of re-sliding every time.
        .animation(PMMotion.feedback, value: UndoToast.isPresented(store.undoAction))
        .animation(PMMotion.feedback, value: store.notice)
        .sheet(item: bound.editingView) { view in
            ViewEditor(view: view)
        }
        .alert(
            "Delete this draft?",
            isPresented: confirmingDraftDeleteShown,
            presenting: store.confirmingDraftDelete
        ) { draft in
            Button("Delete", role: .destructive) { store.deleteDraft(draft) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This can't be undone.")
        }
        .alert("Open mailto: links in DreaMail?", isPresented: $showDefaultMailPrompt) {
            Button("Set as Default") {
                settingDefaultMail = true
                DefaultMailClient.makeDefault { _ in
                    Task { @MainActor in
                        settingDefaultMail = false
                        if DefaultMailClient.isDefault {
                            showDefaultMailPrompt = false
                        }
                    }
                }
            }
            .disabled(settingDefaultMail)
            Button("Not Now", role: .cancel) {
                DefaultMailClient.dismissDefaultOffer()
            }
        } message: {
            Text("When DreaMail is your default email app, browsers and other apps open compose here for mailto: links.")
        }
        .sheet(isPresented: bound.showShortcutsHelp) {
            ShortcutsHelpView(bindings: store.keyBindings)
        }
        .sheet(isPresented: bound.showLabelOrganizer) {
            LabelOrganizer()
        }
        // Snooze is an overlay (not a .sheet): modal sheet presentation on
        // macOS costs ~200–300 ms of window chrome + animation, so the
        // presets felt laggy after `b`. LabelPicker / CommandPalette already
        // use this pattern for the same reason.
        .overlay {
            if store.showCommandPalette {
                CommandPalette()
            }
            if store.showLabelPicker {
                LabelPicker(picker: store.labelPicker)
            }
            if let thread = store.snoozingThread {
                SnoozeSheet(
                    current: thread.snoozeUntil,
                    snooze: { store.snooze(thread, until: $0) },
                    cancel: { store.dismissSnoozePicker() }
                )
                // Reset query/highlight if the target thread changes while open.
                .id(thread.id)
            } else if store.snoozingChecked {
                // Multi-select `h`/`b`: no single "current" snooze date to
                // show, so the sheet's "Unsnooze" clear option stays hidden
                // (it only appears when `current != nil`) and `snooze` is
                // never called with `nil` here.
                SnoozeSheet(
                    current: nil,
                    snooze: { date in
                        guard let date else { return }
                        store.snoozeChecked(until: date)
                    },
                    cancel: { store.dismissSnoozePicker() }
                )
            }
        }
        // Non-modal error banner (a background sync hiccup shouldn't interrupt
        // you). Sits above the undo/notice toast; stays until dismissed.
        .overlay(alignment: .bottom) {
            if let error = store.lastError {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.system(size: 13))
                        .lineLimit(8)
                        .textSelection(.enabled)
                        .frame(maxWidth: 360, alignment: .leading)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(error, forType: .string)
                    }
                    .buttonStyle(.borderless)
                    if store.lastErrorRecovery == .retrySync {
                        Button("Sync") {
                            store.lastError = nil
                            Task { await store.syncAll() }
                        }
                        .buttonStyle(.borderless)
                    } else if store.lastErrorRecovery == .reauthorize {
                        Button("Reauthorize") {
                            UserDefaults.standard.set(SettingsView.Pane.accounts.rawValue,
                                                      forKey: "settingsPane")
                            store.lastError = nil
                            openSettings()
                        }
                        .buttonStyle(.borderless)
                    }
                    Button {
                        store.lastError = nil
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                            .pmHitTarget(extra: 8)
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .foregroundStyle(.secondary)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: PMRadius.md + 2))
                .overlay(RoundedRectangle(cornerRadius: PMRadius.md + 2).strokeBorder(.orange.opacity(0.4)))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                .shadow(color: .black.opacity(0.06), radius: 3, y: 1)
                .padding(.bottom, 76)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.lastError)
        // First-run: guide the Google setup instead of dead-ending on an empty
        // inbox. Disappears the moment an account connects or demo starts.
        .overlay {
            if store.accounts.isEmpty {
                OnboardingView()
            }
        }
        // Read-only cache (F-02): a persistent strip, separate from the error
        // banner, so nothing dismisses it and no later error replaces it.
        .overlay(alignment: .top) {
            if store.storageState == .readOnly, let message = store.storageState.statusMessage {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock.trianglebadge.exclamationmark")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 520, alignment: .leading)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: PMRadius.md))
                .overlay(RoundedRectangle(cornerRadius: PMRadius.md).strokeBorder(.orange.opacity(0.4)))
                .padding(.top, 8)
                .accessibilityElement(children: .combine)
            }
        }
        // Plaintext cache too old to read without migrating it (F-02): show no
        // mailbox — it would look empty — and no onboarding either.
        .overlay {
            if !store.storageState.showsMailbox, let message = store.storageState.statusMessage {
                VStack(spacing: 14) {
                    Image(systemName: "lock.trianglebadge.exclamationmark")
                        .font(.system(size: 40))
                        .foregroundStyle(.orange)
                    Text("Finish encrypting your mail")
                        .font(.title2.weight(.semibold))
                    Text(message)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                        .foregroundStyle(.secondary)
                }
                .padding(40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.background)
                .accessibilityElement(children: .combine)
            }
        }
        .onChange(of: store.undoAction?.id) {
            guard let undo = store.undoAction else { return }
            postAccessibilityAnnouncement("\(undo.label). Undo is available.")
        }
        .onChange(of: store.notice) {
            if let notice = store.notice { postAccessibilityAnnouncement(notice) }
        }
        .onChange(of: store.lastError) {
            if let error = store.lastError { postAccessibilityAnnouncement(error) }
        }
        // One app-level Reduce Motion gate covers the entire rendered body,
        // including compose, toast, search, and error-banner overlays.
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
    }

    private func postAccessibilityAnnouncement(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }

    /// The split view's sidebar column. The system sidebar toggle is removed
    /// HERE, on the sidebar column, as Apple documents for `.sidebarToggle`:
    /// with the modifier only on the `NavigationSplitView`, the system button
    /// ("Hide Sidebar", no ⌃⌘S) still showed in the toolbar next
    /// to ours (owner's report). Ours is `sidebarToggleButton`. Each split
    /// view keeps the modifier too, for the collapsed sidebar
    /// (SidebarToggleUITests counts the buttons in every layout).
    /// The column width stays the outermost modifier, as before: with the
    /// toolbar modifier outside it the sidebar opened at its minimum width,
    /// not the ideal, and the 1|2 divider could not move left
    /// (ChatPanelUITests, train 3).
    ///
    /// With the sidebar shown, our toggle is this column's trailing toolbar
    /// item, against the divider: where the system toggle sat before #232
    /// (owner's report). Items declared on a split view's column go to that
    /// column's part of the toolbar, and with `.automatic` macOS lays them
    /// out leading to trailing in that part (`ToolbarItemPlacement.automatic`
    /// docs), so the flexible spacer before it pushes it to the trailing
    /// edge. Hidden, the column and its items are gone: the root toolbar
    /// shows the button instead, so only one exists at a time.
    private var sidebarColumn: some View {
        Sidebar()
            .toolbar {
                if !sidebarHidden {
                    ToolbarSpacer(.flexible)
                    ToolbarItem { sidebarToggleButton }
                        .pmHideSharedBackground()
                }
            }
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 400)
    }

    @ViewBuilder
    private func mailboxLayout(_ mode: MailLayoutMode) -> some View {
        switch mode {
        case .list:
            NavigationSplitView(columnVisibility: splitVisibility(whenHidden: .detailOnly)) {
                sidebarColumn
            } detail: {
                calendarColumn(listColumnWithSearch)
            }
            .toolbar(removing: .sidebarToggle)
        case .compactDetail:
            NavigationSplitView(columnVisibility: splitVisibility(whenHidden: .detailOnly)) {
                sidebarColumn
            } detail: {
                calendarColumn(detailPane(compact: true))
            }
            .toolbar(removing: .sidebarToggle)
        case .threePane:
            NavigationSplitView(columnVisibility: splitVisibility(whenHidden: .doubleColumn)) {
                sidebarColumn
            } content: {
                listColumnWithSearch
                    .navigationSplitViewColumnWidth(min: 420, ideal: 560)
                    // Inside the split view, so the holder finds it.
                    .background(SplitDividerHolder(isDivider1Pushed: { [splitColumns] in
                        splitColumns.listGave != 0
                    }))
                    // The Calendar panel moves divider 1 through it.
                    .background {
                        if CalendarFeatures.isEnabled { SplitColumnsLocator(columns: splitColumns) }
                    }
            } detail: {
                // The pane buttons belong to this column, declared here, with
                // or without a conversation. As root items they joined the
                // reading pane only while a conversation's toolbar was there;
                // with nothing selected they went to the list column, before
                // the search field (owner's report). A blank toolbar item on
                // the empty pane brought them back but cost the search field
                // its focus at the first click or letter (CI runs
                // 46246836419, 46247942383).
                // The view's title, as an open conversation's toolbar sets it
                // (`ThreadDetailToolbar`): without one, the empty pane's
                // principal items were centred in the column, not at its start.
                calendarColumn(detailPane(compact: false))
                    .navigationTitle(store.isSearchActive ? "Search" : store.selectedView.title)
                    .toolbarRole(.editor)
                    .toolbar {
                        // The column's first items, a flexible space after
                        // them: the toolbar keeps them at the column's start,
                        // with or without a conversation, while the divider
                        // moves (its actions follow the space). A centred
                        // item moved by a measured blank jumped at every
                        // drag (owner's report) and overflowed on macOS 26;
                        // `.navigation` put them in the list column on
                        // macOS 27. With no centred item in this column
                        // (`ThreadDetailToolbar.readingPane`).
                        ToolbarItemGroup { paneButtons }
                        ToolbarSpacer(.flexible)
                    }
            }
            .toolbar(removing: .sidebarToggle)
        case .threadFocus:
            // Full-app conversation: no sidebar / list chrome.
            calendarColumn(detailPane(compact: false))
        }
    }

    /// Center peek: the conversation floats in a card over
    /// the (still-mounted) list. Reuses detailPane, so the WebView pool,
    /// warm payloads, and inline-compose pinning all behave as in focus mode.
    private var centerPeekOverlay: some View {
        GeometryReader { host in
            let card = CenterPeekLayout.cardSize(host: host.size)
            ZStack {
                Color.black.opacity(CenterPeekLayout.backdropOpacity)
                    .contentShape(Rectangle())
                    .onTapGesture { store.threadFocusMode = false }
                detailPane(compact: false)
                    .frame(width: card.width, height: card.height)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(.separator, lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.28), radius: 28, y: 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .transition(.opacity)
    }

    /// Side-by-side compose is active: the layout swaps to the split canvas
    /// and the overlay card fills the right column. Minimizing pauses split
    /// (mailbox comes back); expanding restores it.
    private var splitComposeActive: Bool {
        store.composeRequest?.presentation == .split && !store.composeMinimized
    }

    /// Left column of split compose: the draft's source conversation,
    /// full-height. The right column is empty space the overlay-hosted
    /// ComposeView pins itself to (same view identity as floating/inline,
    /// so entering/leaving split keeps the typed body).
    ///
    /// `NavigationStack` hosts the detail toolbar (exit split, archive/star,
    /// reply, ⋯ More) — without it the column is a bare HStack child and
    /// principal/editor toolbar items never mount.
    @ViewBuilder
    private func splitComposeLayout(hostWidth: CGFloat) -> some View {
        let composeWidth = ComposePlacement.splitComposeWidth(hostWidth: hostWidth)
        HStack(spacing: 0) {
            NavigationStack {
                Group {
                    if let id = store.composeRequest?.boundThreadId,
                       let thread = store.thread(withId: id) {
                        ThreadDetailView(
                            thread: thread,
                            compactMode: false,
                            focusMode: true,
                            splitMode: true,
                            toolbarModel: splitToolbarModel,
                            onBack: { store.exitSplitCompose() },
                            onReply: { msg in
                                store.openCompose(.init(replyTo: msg))
                            })
                            // Fresh view state per conversation, as in the
                            // main detail path: a "load images for this
                            // conversation" opt-in must never carry over.
                            // The Trash view's trashed-only reader is its
                            // own identity there too: leaving the Trash
                            // remounts the live conversation.
                            .id(store.opensTrashReader(threadId: thread.id)
                                ? "\(thread.id)#trash" : thread.id)
                            .modifier(ThreadDetailToolbar(
                                thread: thread,
                                compactMode: false,
                                focusMode: true,
                                splitMode: true,
                                model: splitToolbarModel,
                                onBack: { store.exitSplitCompose() },
                                onReply: { msg in
                                    store.openCompose(.init(replyTo: msg))
                                }))
                    } else {
                        Text("Conversation unavailable")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.mailContent)
            Color.clear
                .frame(width: composeWidth)
                // Reserve width only — clicks land on the trailing compose
                // overlay card, not this spacer.
                .allowsHitTesting(false)
        }
    }

    /// Floating card vs inline vs split. One ComposeView identity
    /// so pop-out / promote keep the typed body.
    @ViewBuilder
    private func composeChrome(_ request: MailStore.ComposeRequest) -> some View {
        let minimized = store.composeMinimized
        let resolved = ComposePlacement.resolvedPresentation(
            request.presentation,
            paneHeight: readingPaneFrame.height)
        // Full screen is a floating card as tall as the host.
        let fullScreen = store.composeFullScreen && !minimized && resolved == .floating
        let presentation: ComposePresentation = fullScreen ? .floating : resolved
        // Minimized always docks like floating regardless of presentation.
        let chromePresentation: ComposePresentation = minimized ? .floating : presentation
        let inline = presentation == .inline && !minimized
        let split = presentation == .split && !minimized
        let chrome = ComposePlacement.cardChrome(
            presentation: chromePresentation,
            minimized: minimized,
            host: composeHostFrame,
            pane: readingPaneFrame,
            layoutMode: layoutMode)
        let splitPad = ComposePlacement.splitPadding
        let inlineHeight = ComposePlacement.effectiveInlineCardHeight(
            paneHeight: readingPaneFrame.height)
        let cardHeight: CGFloat = minimized ? 40
            : fullScreen ? ComposePlacement.fullScreenCardHeight(
                hostHeight: composeHostFrame.height)
            : split ? max(composeHostFrame.height - splitPad * 2, 400)
            : (inline ? inlineHeight
               : ComposePlacement.effectiveFloatingCardHeight(
                    hostHeight: composeHostFrame.height))
        // Pin-to-pane uses a full-host-width HStack so trailing-anchored
        // placement agrees with chrome.leading (leading + width + trailing
        // == host). Leading gutter spans sidebar + list —
        // force hit-through so mailbox clicks still land (defensive even if
        // plain Spacer often ignores hits).
        HStack(spacing: 0) {
            if inline {
                Spacer()
                    .frame(width: chrome.leading)
                    .allowsHitTesting(false)
            }
            ComposeView(request: request)
                .id(request.id)
                // topLeading: an over-wide child must not center-clip under
                // clipShape (footer fixedSize / long tokens on narrow cards).
                .frame(width: chrome.width, height: cardHeight, alignment: .topLeading)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: minimized ? PMRadius.md : PMRadius.lg))
                .pmCardElevation(cornerRadius: minimized ? PMRadius.md : PMRadius.lg,
                                 intense: true)
            if inline {
                Spacer(minLength: 0)
                    .allowsHitTesting(false)
            }
        }
        // The overlay also spans the account rail and the sidebar strip,
        // which the host excludes: without this width the leading inset,
        // measured from the host, put the card that far left, over the list.
        .frame(width: inline && composeHostFrame.width > 1
               ? max(0, composeHostFrame.width - chrome.trailingPadding) : nil)
        .padding(inline
                 ? EdgeInsets(top: 0, leading: 0,
                              bottom: ComposePlacement.inlineBottomPadding,
                              trailing: chrome.trailingPadding)
                 : split
                 ? EdgeInsets(top: splitPad, leading: 0,
                              bottom: splitPad, trailing: chrome.trailingPadding)
                 : EdgeInsets(top: 0, leading: 0,
                              bottom: ComposePlacement.floatingBottomPadding,
                              trailing: chrome.trailingPadding))
        // Animate size when inline demotes to floating (a short pane).
        .animation(.spring(response: 0.3, dampingFraction: 0.85),
                   value: presentation)
    }

    /// The collapsed Chat or Contacts bar's click: makes room by minimizing
    /// a floating compose card; when nothing is left to free, `fallback`
    /// (Chat: full screen beside it).
    private func makeRoomForPanel(fallback: () -> Void = {}) {
        if let request = store.composeRequest, !store.composeFinishing, !store.composeMinimized,
           ComposePlacement.resolvedPresentation(request.presentation,
                                                 paneHeight: readingPaneFrame.height) == .floating {
            store.composeFullScreen = false
            store.composeMode = .minimized
        } else {
            fallback()
        }
    }

    /// The Contacts card, in the Chat card's place (never both at once).
    private var contactsPanel: some View {
        let host = CGSize(width: max(0, composeHostFrame.width - calendarComposeInset),
                          height: composeHostFrame.height)
        let frame = ChatPanelLayout.frame(host: host, fullScreen: false, composeSpan: composeSpan)
        return ContactsPanelView(shell: .shared, frame: frame, onExpand: {
            // No room to free (inline or full-screen compose): close, not a dead click.
            makeRoomForPanel { ContactsPanelShell.shared.panelShown = false }
        })
            .padding(.bottom, frame.bottom)
            .padding(.trailing, frame.trailing + askAIPanelWidth + calendarComposeInset)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// The Chat card, placed by `ChatPanelLayout` left of the compose card.
    /// Its collapsed bar opens it again by minimizing the compose card.
    private var chatPanel: some View {
        let shell = ChatShell.shared
        // The Calendar panel's width is not the cards' room (as compose).
        let host = CGSize(width: max(0, composeHostFrame.width - calendarComposeInset),
                          height: composeHostFrame.height)
        let card = ChatPanelLayout.frame(host: host, fullScreen: shell.fullScreen, composeSpan: composeSpan)
        let frame = ChatPanelLayout.frame(host: host, fullScreen: shell.fullScreen,
                                          composeSpan: composeSpan, minimized: shell.minimized)
        return ChatPanelView(shell: shell, frame: frame, onExpand: {
            shell.minimized = false
            if card.collapsed { makeRoomForPanel { shell.fullScreen = true } }
        })
            .padding(.bottom, frame.bottom)
            .padding(.trailing, frame.trailing + askAIPanelWidth + calendarComposeInset)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// How far the open compose card reaches from the host's trailing edge
    /// (its gutter plus its width, as `composeChrome` places it), or nil.
    private var composeSpan: CGFloat? {
        guard let request = store.composeRequest else { return nil }
        let minimized = store.composeMinimized
        let resolved = ComposePlacement.resolvedPresentation(
            request.presentation, paneHeight: readingPaneFrame.height)
        let fullScreen = store.composeFullScreen && !minimized && resolved == .floating
        let chrome = ComposePlacement.cardChrome(
            presentation: minimized || fullScreen ? .floating : resolved, minimized: minimized,
            host: composeHostFrame, pane: readingPaneFrame, layoutMode: layoutMode)
        return chrome.trailingPadding + chrome.width
    }

    /// True when expanded inline compose is open for the open conversation —
    /// detail pane reserves bottom safe area so the scroll doesn't hide under it.
    /// Keyed on the open conversation, as placement and promotion are: the
    /// highlight can sit elsewhere (Ask AI browsing, the browse debounce).
    private var reservesInlineComposeSpace: Bool {
        guard let req = store.composeRequest,
              !store.composeMinimized,
              req.boundThreadId != nil,
              req.boundThreadId == store.openedThreadId else { return false }
        return ComposePlacement.resolvedPresentation(
                req.presentation,
                paneHeight: readingPaneFrame.height
            ) == .inline
    }

    private var inlineComposeReserveHeight: CGFloat {
        guard reservesInlineComposeSpace else { return 0 }
        return ComposePlacement.inlineReservedHeight(
            paneHeight: readingPaneFrame.height)
    }

    @ViewBuilder
    private var listColumn: some View {
        if store.selectedView == .scheduled {
            ScheduledListView()
        } else if store.selectedView == .outbox {
            OutboxListView()
        } else {
            ThreadListView()
        }
    }

    private var listColumnWithSearch: some View {
        listColumn.modifier(ListSearchToolbar(
            trailingButtons: layoutMode == .list ? paneButtons : nil,
            fillsColumn: layoutMode == .threePane,
            // With the list only the column reaches the window's trailing
            // end, under those buttons, unless a panel ends it first.
            trailingReserve: layoutMode == .list
                ? ListHeaderLayout.trailingReserve(
                    buttons: ListHeaderLayout.paneButtonsWidth + CalendarTitlebarButton.width,
                    columnToWindowEdge: askAIPanelWidth + calendarPushedWidth)
                : 0))
            .background(ToolbarSeparatorHider().accessibilityHidden(true))
            .toolbar {
                // Sidebar hidden: the column's first item, right after the
                // window buttons. In the same builder as the glyph, so it
                // comes first by declaration order: as a root item it came
                // after the glyph with three panes (CI run 47451220214).
                if sidebarHidden {
                    ToolbarItem(placement: .navigation) { sidebarToggleButton }
                        .pmHideSharedBackground()
                }
                // The view glyph next to the title (`ListFolderGlyph`).
                // Shared glass is hidden so it stays a bare icon: no capsule,
                // no scroll-edge flicker with the detail nav trio. Thread
                // lists only, as before (not Scheduled or Outbox).
                if store.selectedView != .scheduled, store.selectedView != .outbox {
                    ToolbarItem(placement: .navigation) { ListFolderGlyph() }
                        .pmHideSharedBackground()
                }
            }
    }

    @ViewBuilder
    private func detailPane(compact: Bool) -> some View {
        // Equatable host: ContentView re-renders for many reasons (compose,
        // toasts, layout) but must not rebuild ThreadDetailView until
        // openedThreadId actually changes.
        DetailPaneHost(
            openedThreadId: store.openedThreadId,
            thread: store.openedThreadId.flatMap { id in
                store.threads.first(where: { $0.id == id })
            },
            compact: compact,
            focusMode: store.threadFocusMode,
            paneHidden: effectivePaneHidden,
            inlineReserve: inlineComposeReserveHeight,
            // Read here because DetailPaneHost is deliberately store-free.
            // Non-mutating, so evaluating it in `body` has no side effects.
            trashReader: OpenFromSearch.showsTrashReader(
                openedId: store.openedThreadId, projected: store.trashViewProjectedIds),
            initialPayload: store.openedThreadId.flatMap {
                store.warmThreadDetail(threadId: $0)
            },
            onBack: {
                if store.threadFocusMode {
                    store.threadFocusMode = false
                } else {
                    store.clearSelection()
                }
            },
            onReply: { msg in
                store.openCompose(.init(replyTo: msg),
                                  readingPaneHidden: effectivePaneHidden)
            }
        )
        .equatable()
    }
}

/// The only focus-derived facts ContentView's body renders from. Held in
/// ContentView `@State` and written only when a value flips, so a focus move
/// between two ordinary rows re-renders nothing at the root.
private struct ListFocusFacts: Equatable {
    /// Something is highlighted (enables "Focus Conversation").
    var hasSelection = false
}

/// Invisible child that owns ContentView's list-focus observation, so the
/// root body (GeometryReader, toolbar, detail pane) does not depend on
/// `ListFocusState`. Its body is a zero-size clear view: re-running it per
/// ↓ / j costs one comparison.
private struct ListFocusObserver: View {
    @EnvironmentObject private var listFocus: ListFocusState
    @Environment(MailStore.self) private var store
    @Binding var facts: ListFocusFacts
    /// Open policy for a focus move; see `ContentView.handleListFocusChange`.
    let onFocusChange: () -> Void

    private var currentFacts: ListFocusFacts {
        let selected = listFocus.id
        return ListFocusFacts(hasSelection: selected != nil)
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: listFocus.id) { onFocusChange() }
            // `initial: true` seeds ContentView before the first focus move.
            .onChange(of: currentFacts, initial: true) { _, new in
                if facts != new { facts = new }
            }
    }
}

/// Isolates reading-pane identity from list-focus churn. Compared only on the
/// fields that should remount or reconfigure the conversation UI.
private struct DetailPaneHost: View, Equatable {
    let openedThreadId: String?
    let thread: MailThread?
    let compact: Bool
    let focusMode: Bool
    let paneHidden: Bool
    let inlineReserve: CGFloat
    /// The open thread is shown from its trashed messages only
    /// (`MailStore.opensTrashReader`). Part of the pane's identity: when it
    /// changes, the pane remounts and loads the other reader.
    let trashReader: Bool
    /// Seeds a remounted `ThreadDetailView` so its first frame already shows
    /// the conversation. Excluded from `==` (below) and safe to go stale: it
    /// is only consumed when `.id(thread.id)` builds a new pane, which cannot
    /// happen without `thread` — which *is* compared — changing first.
    let initialPayload: ThreadDetailPayload?
    let onBack: () -> Void
    let onReply: (Message) -> Void
    @State private var toolbarModel = ThreadToolbarModel()

    // Closures are deliberately excluded, so a skipped body keeps the OLD
    // captures. Safe only while every environment value a closure captures is
    // mirrored by a compared field (onReply's `effectivePaneHidden` ↔
    // `paneHidden`; onBack reads store live). If you capture a new value in a
    // closure, add its mirror here or it will go stale.
    static func == (lhs: DetailPaneHost, rhs: DetailPaneHost) -> Bool {
        lhs.openedThreadId == rhs.openedThreadId
            && lhs.thread == rhs.thread
            && lhs.compact == rhs.compact
            && lhs.focusMode == rhs.focusMode
            && lhs.paneHidden == rhs.paneHidden
            && lhs.inlineReserve == rhs.inlineReserve
            && lhs.trashReader == rhs.trashReader
    }

    var body: some View {
        Group {
            if let thread {
                // The remount (`.id`) must sit inside a container, and the
                // toolbar outside it. With `.id` directly on the column's
                // content, or the toolbar declared inside the remounted
                // view, SwiftUI re-creates every NSToolbarItem per open:
                // measured at over half the main-thread work of opening a
                // conversation. Both halves are needed; either alone is not.
                VStack(spacing: 0) {
                    ThreadDetailView(
                        thread: thread,
                        compactMode: compact,
                        focusMode: focusMode,
                        initialPayload: initialPayload,
                        toolbarModel: toolbarModel,
                        onBack: onBack,
                        onReply: onReply)
                        .id(trashReader ? "\(thread.id)#trash" : thread.id)
                }
                .modifier(ThreadDetailToolbar(
                    thread: thread,
                    compactMode: compact,
                    focusMode: focusMode,
                    model: toolbarModel,
                    initialMessages: initialPayload?.messages,
                    onBack: onBack,
                    onReply: onReply))
            } else {
                Text("Select a conversation")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .foregroundStyle(.secondary)
            }
        }
        .background(Color.mailContent)
        // Keep the last messages above the overlay card.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: inlineReserve)
                .accessibilityHidden(true)
        }
        .animation(nil, value: inlineReserve)
        // Publish the reading column's global frame for inline compose pin.
        // MUST sit outside the safeAreaInset: the reserve height is computed
        // from this measurement, so measuring inside the inset feeds the
        // reserve back into its own input — at window heights below ~1050pt
        // the two maps have no fixed point and layout livelocks (396↔592
        // oscillation, 99% CPU, unbounded memory; shipped in 72d6524).
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: ReadingPaneFrameKey.self,
                    value: geo.frame(in: .global))
            }
        )
    }
}

// MARK: - ContentView keyboard helpers (extension keeps main struct smaller)

private extension ContentView {

    /// Offer to claim `mailto:` once, after onboarding (account connected).
    /// macOS still shows its own confirmation when the user accepts.
    func considerDefaultMailPrompt() {
        guard !store.demoMode,
              !store.accounts.isEmpty,
              DefaultMailClient.shouldOfferDefault,
              !showDefaultMailPrompt else { return }
        showDefaultMailPrompt = true
    }

    /// Gmail-style single-key shortcuts plus Cmd-K. Ignores events when a
    /// text field, the search bar, or a sheet has focus.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        store.viewCommandHandler = { command in
            switch command {
            case .open: openSelectedFromKeyboard()
            case .backToList: backToList()
            case .archiveNext, .archivePrevious:
                // Gmail's `[` / `]` act on the open conversation only.
                guard BackToList.conversationOnScreen(
                    layoutMode: layoutMode,
                    openedThread: store.openedThreadId != nil) else { return }
                store.archiveOpenConversation(
                    goToPrevious: command == .archivePrevious)
            case .nextMessage, .previousMessage, .expandAll, .collapseAll:
                // Gmail's `n` `p` `;` `:` act inside the open conversation.
                guard BackToList.conversationOnScreen(
                    layoutMode: layoutMode,
                    openedThread: store.openedThreadId != nil),
                      let action = MessageNavigation.Action(command) else { return }
                store.requestConversationKey(action)
            default: break
            }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak store] event in
            guard let store else { return event }
            // Settings is capturing a key for rebinding — don't run shortcuts.
            if store.keyBindings.capturing { return event }
            // Any sheet or alert is up (new label, Organize Labels, filter,
            // signature, default-mail prompt, label menu dialogs, the "l"
            // picker's "Create new"...): its keys, Esc included, belong to
            // it. The event's window is the sheet (`sheetParent`), or the
            // main window holding one (`attachedSheet`), or a popover of a
            // sheet (the colour palette in Organize Labels: its `parent`
            // is the sheet). Single letters like "e" and "#" were already
            // blocked behind a sheet (`MailboxKeyGate`); what this stops is
            // Escape walking the mailbox ladder (reading pane, checks,
            // search) and the other shortcuts (⌘1-9, ⌃F, ⌘K) acting behind
            // a dialog. The shortcuts help is the one sheet that needs `?`
            // and Esc handled below.
            if !store.showShortcutsHelp, DialogKeyOwnership.owns(event.window) {
                return event
            }
            // A label menu dialog is up (Edit, colour, Remove, failure):
            // its keys, Esc included, belong to it. Kept: it is set before
            // the sheet window attaches.
            if store.labelMenu.presentsDialog { return event }
            // Quick Look panel is up: every key (Esc, space, arrows) belongs
            // to the panel — the Esc ladder below must not close the reading
            // pane underneath it. `event.window is QLPreviewPanel` misses the
            // case where the local monitor still sees the main window.
            if QuickLookKeyOwnership.claimsKeys(
                eventWindowIsPreviewPanel: event.window is QLPreviewPanel,
                previewPanelVisible: QLPreviewPanel.sharedPreviewPanelExists()
                    && QLPreviewPanel.shared().isVisible) {
                return event
            }
            // The snooze overlay runs its own monitor (↑/↓/Return/Esc while
            // typing a date) — everything must pass through untouched. Same
            // for the bulk variant opened over a multi-select.
            if store.snoozingThread != nil || store.snoozingChecked { return event }
            // The Calendar panel's keys: Escape while its popover is up,
            // Return and Space on its selected event (the last click there).
            if store.calendarPanelOwnsKey(event) { return event }
            // The "Add reaction" picker: Esc closes it. Its popover does not
            // take the keyboard focus, so the event comes from the main
            // window and would walk the mailbox's Esc ladder instead.
            if event.keyCode == 53, store.reactionPickerMessageId != nil {
                store.reactionPickerMessageId = nil
                return nil
            }
            // Its full emoji grid's search (DEC-139): typing goes there,
            // not to the mailbox's shortcuts, for the same reason.
            if store.reactionPickerMessageId != nil, let query = store.reactionSearch,
               event.window?.identifier?.rawValue.contains("Settings") != true,
               !TextFocus.isEditing(event.window?.firstResponder),
               event.modifierFlags.isDisjoint(with: [.command, .control, .option]) {
                if event.keyCode == 51 {
                    store.reactionSearch = String(query.dropLast())
                    return nil
                }
                // Not control characters, nor the arrow and function keys'
                // private-use ones (U+F700-F8FF).
                if let typed = event.characters, !typed.isEmpty,
                   !typed.unicodeScalars.contains(where: {
                       CharacterSet.controlCharacters.contains($0) || (0xF700...0xF8FF).contains($0.value)
                   }) {
                    store.reactionSearch = query + typed
                    return nil
                }
            }
            // Esc in the Contacts panel clears its search, then closes it.
            if event.keyCode == 53, ContactsPanelShell.shared.escape() { return nil }
            // The Chat panel's keys, while the focus is in it: no mail
            // shortcut fires there; Esc closes it unless typing (DEC-118).
            if ChatFeatures.isEnabled {
                let shell = ChatShell.shared
                let responder = event.window?.firstResponder
                // ⌘V of an image or files in the compose box: chips.
                if event.charactersIgnoringModifiers == "v",
                   event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                   shell.composeFocused, shell.ownsFocus(responder), let id = shell.openedId,
                   shell.canSend(id), shell.attach(pasteboard: .general, to: id) {
                    return nil
                }
                switch ChatPanelKeys.route(
                    keyCode: event.keyCode, shift: event.modifierFlags.contains(.shift),
                    command: event.modifierFlags.contains(.command),
                    panelShown: shell.panelShown,
                    // Full screen hides the mail columns: their keys stay out
                    // (a compose field beside it keeps its own).
                    panelHasFocus: shell.ownsFocus(responder)
                        || (shell.fullScreen && !shell.minimized && !TextFocus.isEditing(responder)),
                    editingText: TextFocus.isEditing(responder),
                    mentionOpen: shell.mentionListShown,
                    composeEmpty: shell.composeFocused && shell.editing == nil
                        && (shell.openedId.flatMap { shell.drafts[$0] } ?? "").isEmpty
                        && (shell.openedId.flatMap { shell.uploads[$0] } ?? []).isEmpty) {
                case .mail: break
                case .format(let style):
                    if let id = shell.openedId {
                        shell.format(style, in: shell.editFocused ? ChatShell.editKey(id) : id,
                                     textView: responder as? NSTextView)
                    }
                    return nil
                case .editLast:
                    if let id = shell.openedId { shell.editLast(id) }
                    return nil
                case .mentionMove(let step):
                    shell.moveMention(step)
                    return nil
                case .mentionPick:
                    shell.pickMention(textView: responder as? NSTextView)
                    return nil
                case .mentionClose:
                    shell.mention = nil
                    return nil
                case .panel: return event
                case .closePanel:
                    shell.panelShown = false
                    return nil
                case .leaveCompose:
                    // Esc in a message being edited cancels the edit and goes
                    // back to the compose box (Chat web).
                    if shell.editFocused {
                        shell.cancelEdit()
                        shell.composeFocusRequest += 1
                        return nil
                    }
                    // Into the card, so the next Esc closes the panel.
                    event.window?.makeFirstResponder(shell.focusAnchor)
                    return nil
                case .newLine:
                    (responder as? NSTextView)?.insertNewlineIgnoringFieldEditor(nil)
                    return nil
                }
            }
            // ⇧⌘↩ toggles side-by-side compose (conversation | draft). Runs
            // before the compose-typing passthrough so it works mid-sentence.
            if event.modifierFlags.intersection([.command, .shift, .option, .control])
                == [.command, .shift],
               event.keyCode == 36, store.composeRequest != nil {
                store.toggleSplitCompose()
                return nil
            }
            // Compose Esc ladder (before NSText passthrough): expanded compose
            // owns Esc while open, but priority is explicit — never local-
            // monitor install order (FIFO; an early `return nil` starves later
            // monitors). Pure policy in ComposeEsc.intent.
            if event.keyCode == 53 {
                let isSettings = event.window?.identifier?.rawValue
                    .contains("Settings") == true
                // Mid-finish (Send awaiting persist) is not "expanded" for Esc:
                // save-and-close already ran; don't re-queue it.
                let composeExpanded = ComposeKeyOwnership.claimsTyping(
                    hasRequest: store.composeRequest != nil,
                    minimized: store.composeMinimized,
                    finishing: store.composeFinishing)
                let isSplit = store.composeRequest?.presentation == .split
                    && !store.composeFinishing
                switch ComposeEsc.intent(
                    isSettingsWindow: isSettings,
                    fromPickerOpen: store.fromPickerOpen,
                    slashPickerVisible: store.slashPickerVisible,
                    commandPaletteOpen: store.showCommandPalette,
                    searchActive: store.searchActive,
                    composeExpanded: composeExpanded,
                    isSplit: isSplit) {
                case .passThrough:
                    // Settings: when compose is nil/minimized the mailbox Esc
                    // ladder below owns blur-then-close; with expanded compose
                    // that gate is skipped and AppKit gets the event (pre-existing).
                    break
                case .dismissFromPicker:
                    store.dismissFromPicker()
                    return nil
                case .dismissSlashPicker:
                    store.dismissSlashPicker()
                    return nil
                case .closeCommandPalette:
                    store.mailboxOverlay = nil
                    return nil
                case .dismissSearchFocus:
                    // Keep the draft; drop search focus/panel (three-pane +
                    // floating compose + `/` must not save-and-close).
                    event.window?.makeFirstResponder(nil)
                    store.dismissSearchPanel()
                    return nil
                case .exitSplit:
                    store.exitSplitCompose()
                    return nil
                case .saveAndCloseCompose:
                    store.requestComposeEsc()
                    return nil
                case .fallThrough:
                    break
                }
            }
            // Expanded compose + typing: every chord belongs to the text system
            // / compose handlers (⌘K insert-link, ⌃F/⌃K caret motion, …), not
            // app-level shortcuts. Minimized compose resigns focus so inbox
            // keys work again. Mid-finish (Send awaiting
            // persist) also yields so `g i` is not typed into the body. Esc
            // for compose is handled above so it is not trapped here.
            if ComposeKeyOwnership.claimsTyping(
                    hasRequest: store.composeRequest != nil,
                    minimized: store.composeMinimized,
                    finishing: store.composeFinishing),
               event.window?.firstResponder is NSText {
                return event
            }
            let mods = event.modifierFlags.intersection([.command, .option, .control])
            if mods == .command, event.charactersIgnoringModifiers == "k" {
                store.mailboxOverlay = store.showCommandPalette ? nil : .commands
                return nil
            }
            // ⌘↩: Send when expanded compose owns the chord (button shortcut).
            // Otherwise toggle thread focus mode (conversation fills the app).
            // Plain ⌘ only — ⌘⇧↩ is side-by-side compose (handled above) and
            // must never fall through to focus when no compose is open.
            if mods == .command, event.keyCode == 36,
               !event.modifierFlags.contains(.shift) {
                let composeClaimsReturn = ComposeKeyOwnership.claimsTyping(
                    hasRequest: store.composeRequest != nil,
                    minimized: store.composeMinimized,
                    finishing: store.composeFinishing)
                if !composeClaimsReturn, store.selectedThreadId != nil {
                    store.threadFocusMode.toggle()
                    return nil
                }
            }
            // ⌘↑/⌘↓: jump to the first / last conversation. Never while a
            // text field owns the caret (⌘arrows are line start/end there).
            if mods == .command, !event.modifierFlags.contains(.shift),
               event.keyCode == 125 || event.keyCode == 126,
               !store.showCommandPalette, !store.showLabelPicker,
               store.editingView == nil,
               !TextFocus.isEditing(event.window?.firstResponder) {
                browseKeyIsRepeat = event.isARepeat
                store.jumpSelection(toEnd: event.keyCode == 125)
                return nil
            }
            // ⌘1 = All accounts, ⌘2… = individual accounts, in rail order
            // (one shortcut per inbox).
            if mods == .command, let chars = event.charactersIgnoringModifiers,
               chars.count == 1, let digit = Int(chars), (1...9).contains(digit) {
                switch UnifiedInbox.shortcut(digit: digit, enabled: store.unifiedInboxEnabled,
                                             railOrder: store.accounts.map(\.id)) {
                case .unified:
                    store.setActiveAccount(nil)
                    return nil
                case .account(let id):
                    store.setActiveAccount(id)
                    return nil
                case .none:
                    return event
                }
            }
            if mods == .control, event.charactersIgnoringModifiers == "f" {
                store.showFilterMenu.toggle()
                return nil
            }
            // ⌘Z undoes the pending toast action (archive/trash/send…). Bare
            // `z` is the rebindable single-key below; this chord is the macOS
            // standard and must not rely on a SwiftUI button shortcut (those
            // often miss when the toast has just appeared). Match the bare-key
            // overlay guards (palette / label picker / view editor) so ⌘Z and
            // `z` agree. Never steal text undo while expanded compose owns typing.
            // After Send, a lagging AppKit re-steal can leave an editable NSText
            // first responder with no compose claiming typing — allow ⌘Z to
            // cancel pending send in that window (same class as post-Send `e`).
            if mods == .command,
               !event.modifierFlags.contains(.shift),
               event.charactersIgnoringModifiers?.lowercased() == "z",
               store.undoAction != nil,
               !store.showCommandPalette,
               !store.showLabelPicker,
               !store.showShortcutsHelp,
               store.editingView == nil,
               ComposeKeyOwnership.allowsMailboxKeys(
                   hasRequest: store.composeRequest != nil,
                   minimized: store.composeMinimized,
                   finishing: store.composeFinishing),
               !(TextFocus.isEditing(event.window?.firstResponder)
                 && ComposeKeyOwnership.textFocusBlocksMailboxKeys(
                     finishing: store.composeFinishing)
                 && !ComposeKeyOwnership.undoChordBypassesTextFocus(
                     pendingSend: store.pendingSend != nil,
                     composeClaimsTyping: ComposeKeyOwnership.claimsTyping(
                         hasRequest: store.composeRequest != nil,
                         minimized: store.composeMinimized,
                         finishing: store.composeFinishing))) {
                store.perform(.undo)
                return nil
            }
            // ⌘A selects every thread currently loaded in the list (Gmail-
            // style select-all), mirroring the checkbox multi-select. It
            // yields to anything that already owns ⌘A: editable fields
            // (search, compose, address chips, Settings…), the selectable
            // conversation text, and the HTML body's web view all keep the
            // OS's native Select All. Note this uses `ownsSelectAll`, not
            // the bare-key `isEditing` — reading a message must not turn
            // "select the message" into "check every thread".
            if mods == .command,
               !event.modifierFlags.contains(.shift),
               event.charactersIgnoringModifiers?.lowercased() == "a",
               event.window == NSApp.mainWindow,
               !store.showCommandPalette,
               !store.showLabelPicker,
               !store.showShortcutsHelp,
               store.editingView == nil,
               ComposeKeyOwnership.allowsMailboxKeys(
                   hasRequest: store.composeRequest != nil,
                   minimized: store.composeMinimized,
                   finishing: store.composeFinishing),
               !TextFocus.ownsSelectAll(event.window?.firstResponder) {
                store.checkAllVisibleThreads()
                return nil
            }
            // ⌘L copies a gmail.com conversation URL for the focused
            // thread. Yield to typing in
            // search/compose/Settings (`isEditing`), but fire while reading
            // the conversation — unlike ⌘A, ⌘L is not a text-system chord.
            if mods == .command,
               !event.modifierFlags.contains(.shift),
               event.charactersIgnoringModifiers?.lowercased() == "l",
               event.window == NSApp.mainWindow,
               !store.showCommandPalette,
               !store.showLabelPicker,
               !store.showShortcutsHelp,
               store.editingView == nil,
               ComposeKeyOwnership.allowsMailboxKeys(
                   hasRequest: store.composeRequest != nil,
                   minimized: store.composeMinimized,
                   finishing: store.composeFinishing),
               !TextFocus.isEditing(event.window?.firstResponder),
               let thread = store.selectedThread {
                store.copyThreadLink(thread)
                return nil
            }
            if store.showCommandPalette, event.keyCode == 53 {  // esc
                store.mailboxOverlay = nil
                return nil
            }
            if store.showShortcutsHelp, event.keyCode == 53 {  // esc
                store.showShortcutsHelp = false
                return nil
            }
            // While the help sheet is up, ? still closes it, but no other bare
            // key may fall through to mail actions on the background selection.
            if store.showShortcutsHelp {
                if event.charactersIgnoringModifiers == "?" {
                    store.showShortcutsHelp = false
                    return nil
                }
                return event
            }
            if store.showLabelPicker {
                let picker = store.labelPicker
                // The "Create new" sheet on top is covered by the sheet
                // rule at the top of the monitor.
                switch event.keyCode {
                case 53:  // esc
                    store.mailboxOverlay = nil
                    return nil
                case 125:  // down — picker clamps to the filtered list
                    picker.highlight += 1
                    picker.navigated = true
                    return nil
                case 126:  // up
                    picker.highlight = max(picker.highlight - 1, 0)
                    picker.navigated = true
                    return nil
                case 36, 76:  // return / keypad enter: apply and close (or create)
                    // Handled here, not by the text field's onSubmit — before
                    // the field wins focus, Return would otherwise be eaten
                    // by the default branch below (it's a control character,
                    // so it neither deletes nor appends).
                    // A held Return must not fire again (several creates) or
                    // reach the list once the picker is gone.
                    if event.isARepeat { return nil }
                    store.labelPickerActivateHighlighted(closeAfterApply: true)
                    return nil
                case 49 where picker.navigated:  // space after arrows: toggle, stay open
                    store.labelPickerActivateHighlighted(closeAfterApply: false)
                    return nil
                default:
                    // If the picker's text field hasn't grabbed focus yet (it
                    // can lose the race right after opening), typed characters
                    // would fall through to the thread list's type-select.
                    // Route them into the filter query instead.
                    if mods.isEmpty, !(event.window?.firstResponder is NSTextView) {
                        if event.keyCode == 51 {  // delete
                            if !picker.query.isEmpty { picker.query.removeLast() }
                        } else if let chars = event.charactersIgnoringModifiers, !chars.isEmpty,
                                  !chars.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                            picker.query += chars
                        }
                        return nil
                    }
                }
            }
            // Search dropdown open: ↑/↓/Enter drive the panel directly, so
            // `/` → arrows → Enter works without ever leaving the keyboard.
            // Intercepted here so the text field never sees them. Main window
            // only — Settings keeps its own arrows/Enter even while the
            // search field technically still holds main-window focus.
            if store.searchActive, mods.isEmpty, event.window == NSApp.mainWindow {
                switch event.keyCode {
                case 125:  // down — panel clamps to its rows
                    store.searchHighlight += 1
                    return nil
                case 126:  // up
                    store.searchHighlight = max(store.searchHighlight - 1, 0)
                    return nil
                case 36:   // return — run the highlighted row
                    store.searchActivateToken += 1
                    return nil
                default:
                    break
                }
            }
            // Esc: first press while typing (e.g. in search) drops focus back
            // to the list; otherwise it closes the reading pane
            // but KEEPS the selection, so you stay where you are.
            // Expanded compose / view editor keep their own Esc behavior;
            // minimized / mid-finish compose does not block Esc.
            if event.keyCode == 53,
               ComposeKeyOwnership.allowsMailboxKeys(
                   hasRequest: store.composeRequest != nil,
                   minimized: store.composeMinimized,
                   finishing: store.composeFinishing),
               store.editingView == nil {
                // A held Esc must not outlive the dialog it dismissed: once a
                // sheet (label edit, picker...) has closed on the first
                // keyDown, the repeats would walk this ladder and collapse
                // the reading pane. Gmail: a held Esc closes one thing only.
                if event.isARepeat { return nil }
                // The global monitor also fires for the Settings window. There,
                // Esc should close Settings and return to the mailbox — not
                // toggle the main window's reading pane. Drop text-field focus
                // first so an in-progress edit commits before the window closes.
                if let window = event.window,
                   window.identifier?.rawValue.contains("Settings") == true {
                    if window.firstResponder is NSTextView
                        || window.firstResponder is NSTextField {
                        window.makeFirstResponder(nil)
                        return nil
                    }
                    window.close()
                    return nil
                }
                // Editable only: selectable conversation text holding focus
                // must not turn the first Esc into a blur, or leaving a
                // full-window conversation would cost two presses.
                if TextFocus.isEditing(event.window?.firstResponder) {
                    event.window?.makeFirstResponder(nil)
                    // Drop the `/` panel immediately on Esc (don't wait for
                    // the deferred blur dismiss used by mouse clicks).
                    if store.searchActive { store.dismissSearchPanel() }
                    return nil
                }
                // Panel still up after the field already blurred (click-away
                // grace window) — next Esc closes it.
                if store.searchActive {
                    store.dismissSearchPanel()
                    return nil
                }
                // Clear multi-select checks first (Gmail-style Esc ladder).
                if !store.checkedThreadIds.isEmpty {
                    store.clearCheckedThreads()
                    return nil
                }
                // Exit full-app conversation before collapsing the pane.
                if store.threadFocusMode {
                    store.threadFocusMode = false
                    return nil
                }
                // Next Esc drops an active search back to the plain inbox
                // (so from the search field, Esc-Esc gets you home).
                if !store.committedSearch.isEmpty || !store.searchText.isEmpty {
                    store.clearSearch()
                    return nil
                }
                if layoutMode == .compactDetail {
                    store.clearSelection()
                    return nil
                }
                if !fullWindowThreads, !readingPaneHidden {
                    readingPaneHidden = true
                    return nil
                }
            }
            let finishingCompose = store.composeFinishing
            let textEditing = TextFocus.isEditing(event.window?.firstResponder)
            // A window other than the main one (e.g. Settings) being key
            // must not let these shortcuts act on the invisible main-window
            // thread list behind it, and no single key fires while an
            // editable field owns the keyboard (MailboxKeyGate).
            guard MailboxKeyGate.allowsSingleKeys(.init(
                unmodified: mods.isEmpty,
                isMainWindow: event.window == NSApp.mainWindow,
                commandPaletteOpen: store.showCommandPalette,
                labelPickerOpen: store.showLabelPicker,
                viewEditorOpen: store.editingView != nil,
                hasComposeRequest: store.composeRequest != nil,
                composeMinimized: store.composeMinimized,
                composeFinishing: finishingCompose,
                textEditing: textEditing))
            else { return event }
            // After the guards: mid-finish with a lagging body focus — resign
            // so the key is not also typed into a finishing draft.
            if finishingCompose, textEditing {
                event.window?.makeFirstResponder(nil)
            }
            // After `g` or `*`, the next key belongs to the sequence whatever
            // it is: ahead of `/`, the arrows and the Shift chords, so `* u`
            // typed with Shift still down selects unread instead of marking
            // the focused conversation unread, and `g` then an unknown key
            // is eaten rather than run (ShortcutKeyRouter).
            if store.hasPendingShortcutPrefix,
               let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
                _ = store.handleKey(chars)
                return nil
            }
            // Gmail's `/`: jump focus to the search field.
            if event.charactersIgnoringModifiers == "/" {
                revealSearch()
                return nil
            }
            // Arrow keys: ↑/↓ browse the list without opening the pane
            // (Enter or a click opens the selected thread); ←/→ hide/show
            // the sidebar. Ask AI owns ↑/↓ for scrolling while it is on
            // screen — the mailbox key would otherwise open the next email.
            switch event.keyCode {
            case 123:  // left — collapse the sidebar
                withAnimation { sidebarHidden = true }
                return nil
            case 124:  // right — reveal the sidebar
                withAnimation { sidebarHidden = false }
                return nil
            case 125:  // down (⇧↓ extends the multi-select range)
                browseKeyIsRepeat = event.isARepeat
                if event.modifierFlags.contains(.shift) {
                    store.extendSelection(1)
                } else if askAIVisible(in: event.window),
                          scrollPane(in: event.window, up: false, page: false) {
                    return nil
                } else {
                    store.moveSelection(1, intent: .browse)
                }
                return nil
            case 126:  // up (⇧↑ extends the multi-select range)
                browseKeyIsRepeat = event.isARepeat
                if event.modifierFlags.contains(.shift) {
                    store.extendSelection(-1)
                } else if askAIVisible(in: event.window),
                          scrollPane(in: event.window, up: true, page: false) {
                    return nil
                } else {
                    store.moveSelection(-1, intent: .browse)
                }
                return nil
            case 36:   // return (Gmail's other open key is the rebindable `o`)
                // Not on auto-repeat: a Return held through the label picker
                // would otherwise open the conversation when it closes.
                if event.isARepeat { return nil }
                openSelectedFromKeyboard()
                return nil
            case 115:  // home — first conversation
                browseKeyIsRepeat = false
                store.jumpSelection(toEnd: false)
                return nil
            case 119:  // end — last conversation
                browseKeyIsRepeat = false
                store.jumpSelection(toEnd: true)
                return nil
            case 49:   // space — page the reading pane (⇧ pages up); with
                       // no open conversation it opens the selection (Gmail).
                if store.openedThreadId != nil, !effectivePaneHidden,
                   pageReadingPane(in: event.window,
                                   up: event.modifierFlags.contains(.shift)) {
                    return nil
                }
                if !event.modifierFlags.contains(.shift),
                   let thread = store.selectedThread,
                   !store.isDraftOnly(thread) {
                    detailSelectionTask?.cancel()
                    store.openDetail(thread.id)
                    if opensFullWindow { store.threadFocusMode = true }
                }
                return nil
            default:
                break
            }
            guard let chars = event.charactersIgnoringModifiers else { return event }
            // Gmail Shift+I / Shift+U mark read / unread, Shift+N refreshes.
            // Fixed chords (not in KeyBindings): charactersIgnoringModifiers
            // keeps Shift on letters ("I"/"U"/"N"), so they must be handled
            // before the single-key lookup lowercases them. Drop auto-repeat:
            // a held chord must not fire again on every repeat.
            let shiftOnly = event.modifierFlags
                .intersection([.command, .option, .control, .shift]) == [.shift]
            if let chord = GmailMarkReadKeys.chord(key: chars, shiftOnly: shiftOnly) {
                if !event.isARepeat {
                    store.applyGmailMarkReadChord(chord)
                }
                return nil
            }
            if GmailRefreshKey.matches(key: chars, shiftOnly: shiftOnly) {
                if !event.isARepeat {
                    Task { await store.syncAll() }
                }
                return nil
            }
            // Shift + the next/prev browse keys (j/k by default) extends the
            // multi-select range, matching ⇧↑/⇧↓. Checked before handleKey:
            // letter normalization there would otherwise treat ⇧J as plain j.
            // Letters only: a next/prev rebind to a symbol key (e.g. "!")
            // already needs Shift to type, and must keep plain navigation.
            if shiftOnly, chars.rangeOfCharacter(from: .letters) != nil,
               let command = store.keyBindings.command(for: chars),
               command == .next || command == .prev {
                browseKeyIsRepeat = event.isARepeat
                store.extendSelection(command == .next ? 1 : -1)
                return nil
            }
            // j/k (and other rebindable browse keys) also auto-repeat; pass
            // through so held navigation coalesces like ↑/↓.
            browseKeyIsRepeat = event.isARepeat
            // A held `m` or `v` must not toggle mute back and forth or reopen
            // the picker on every repeat.
            if event.isARepeat, !store.hasPendingShortcutPrefix,
               let command = store.keyBindings.command(for: chars),
               command.ignoresAutoRepeat {
                return nil
            }
            if store.handleKey(chars) { return nil }
            // Unhandled printable keys must not fall through: SwiftUI List
            // type-selects to the first row starting with that letter, which
            // fights Gmail-style single-key bindings on random taps.
            if !chars.isEmpty,
               !chars.unicodeScalars.contains(where: {
                   CharacterSet.controlCharacters.contains($0)
               }) {
                return nil
            }
            return event
        }
    }

    /// Return / Gmail `o`: open the focused conversation (a draft-only
    /// thread opens its draft in compose instead).
    private func openSelectedFromKeyboard() {
        guard let thread = store.selectedThread else { return }
        if store.isDraftOnly(thread) {
            store.editDraft(inThread: thread)
            store.clearSelection()
            // Floating, as from a click (`openClickedThread`).
            store.promoteInlineComposeIfNeeded(openThreadId: nil, readingPaneHidden: true)
            return
        }
        detailSelectionTask?.cancel()
        store.openDetail(thread.id)
        if opensFullWindow { store.threadFocusMode = true }
    }

    /// Gmail `u`: back to the conversation list. The selection stays on the
    /// conversation just read, so j/k carry on from it (Gmail keeps its
    /// cursor). In a narrow window only the mounted conversation closes.
    private func backToList() {
        switch BackToList.action(layoutMode: layoutMode,
                                 threadFocus: store.threadFocusMode) {
        case .exitThreadFocus: store.threadFocusMode = false
        case .closeConversation:
            detailSelectionTask?.cancel()
            store.openDetail(nil)
        case .stay: break
        }
    }

    /// Page the reading pane one viewport (minus a reading overlap) for
    /// Space / Shift+Space. Returns false when there is nothing to scroll
    /// (short conversation, or already at the edge).
    private func pageReadingPane(in window: NSWindow?, up: Bool) -> Bool {
        scrollPane(in: window, up: up, page: true)
    }

    /// Ask AI is actually on screen (wide enough host + toggled on).
    /// Live from the event window so the key monitor does not stale-capture
    /// the last GeometryReader width.
    private func askAIVisible(in window: NSWindow?) -> Bool {
        AskAILayout.showsPanel(
            hostWidth: window?.contentView?.bounds.width ?? 0,
            enabled: store.showAskAI && AIFeatures.isEnabled)
    }

    /// Scroll the rightmost non-list pane (Ask AI when it is up, else the
    /// conversation). `page` is Space; otherwise one arrow-key line.
    private func scrollPane(in window: NSWindow?, up: Bool, page: Bool) -> Bool {
        guard let scrollView = Self.readingPaneScrollView(in: window) else {
            return false
        }
        let clip = scrollView.contentView
        let contentHeight = Double(scrollView.documentView?.frame.height ?? 0)
        let target = page
            ? ReadingPaneSpaceScroll.pageTarget(
                current: clip.bounds.origin.y,
                viewportHeight: clip.bounds.height,
                contentHeight: contentHeight,
                up: up)
            : ReadingPaneSpaceScroll.lineTarget(
                current: clip.bounds.origin.y,
                viewportHeight: clip.bounds.height,
                contentHeight: contentHeight,
                up: up)
        guard let target else { return false }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = page ? 0.18 : 0.08
            context.allowsImplicitAnimation = true
            clip.animator().setBoundsOrigin(
                NSPoint(x: clip.bounds.origin.x, y: target))
            scrollView.reflectScrolledClipView(clip)
        }
        return true
    }

    /// The conversation pane's vertical NSScrollView: the rightmost
    /// scrollable scroll view that is not a List/table (thread list and
    /// sidebar are NSTableViews) and not inside a text view.
    private static func readingPaneScrollView(in window: NSWindow?)
        -> NSScrollView? {
        guard let root = window?.contentView else { return nil }
        var candidates: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView {
                let doc = scroll.documentView
                let isText = doc is NSTableView || doc is NSTextView
                let scrollable = (doc?.frame.height ?? 0)
                    > scroll.contentView.bounds.height + 1
                if !isText, scrollable, scroll.frame.height > 200 {
                    candidates.append(scroll)
                }
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(root)
        return candidates.max {
            $0.convert($0.bounds.origin, to: nil).x
                < $1.convert($1.bounds.origin, to: nil).x
        }
    }

    /// Open from a mouse click — immediately, no debounce. Also serves
    /// re-clicks on the already-selected row (openSelectedToken), where the
    /// List selection binding never fires. Non-navigation intents
    /// (auto-advance, restore-focus) swap the mounted detail but never
    /// redirect drafts to compose or reveal a pane the user hid.
    private func openClickedThread(_ selectedId: String,
                                   intent: ThreadSelectionIntent = .click) {
        detailSelectionTask?.cancel()
        store.openDetail(selectedId)
        if intent.redirectsDraftToCompose,
           let thread = store.selectedThread,
           store.isDraftOnly(thread) {
            store.editDraft(inThread: thread)
            store.clearSelection()
            // Gmail: a draft from Drafts is the floating window. Its thread
            // was opened above, but there is no conversation to dock under.
            store.promoteInlineComposeIfNeeded(openThreadId: nil, readingPaneHidden: true)
            return
        }
        guard intent.opensConversation else { return }
        if opensFullWindow { store.threadFocusMode = true }
    }

    /// Open the detail pane for a browse selection. Single keypresses open with
    /// no delay; auto-repeating keys coalesce through a short settle. A newer
    /// selection cancels in-flight work so only the latest id opens.
    private func scheduleDetailSelection(_ id: String) {
        detailSelectionTask?.cancel()
        let settle = DetailOpenPolicy.settleNanoseconds(
            isKeyRepeat: browseKeyIsRepeat,
            keyRepeatInterval: NSEvent.keyRepeatInterval)
        // Consume the repeat flag: every browse keypress re-arms it before
        // moveSelection, but a mouse click or programmatic selection after a
        // held-key burst must not inherit the burst's settle delay.
        browseKeyIsRepeat = false
        detailSelectionTask = Task { @MainActor in
            if settle > 0 {
                do {
                    try await Task.sleep(nanoseconds: settle)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }
            guard store.selectedThreadId == id else { return }
            store.openDetail(id)
        }
    }
}

struct Sidebar: View {
    @Environment(MailStore.self) var store
    @Environment(\.mailAccent) private var accent
    /// `@Environment` has no projected value, so controls that need two-way
    /// access to the store go through this instead of `$store`.
    private var bound: Bindable<MailStore> { Bindable(store) }

    /// The sidebar List's selection. Under UI tests every write is recorded
    /// with the event behind it (UITestBreadcrumbs): on macOS 27 the list
    /// was seen moving to the next label after a context menu closed.
    /// While a search is active it reads nil (no row highlighted, as Gmail),
    /// but `selectedView` is never changed by that. A write then counts only
    /// with a real click or key behind it: macOS 27 may write a selection on
    /// its own when the value turns nil, which must not change the view. A
    /// click on the current folder ends the search (`goTo`).
    private var selectedViewBinding: Binding<MailboxView?> {
        Binding(get: { store.highlightedView }, set: { new in
            guard let new else { return }
            let type = NSApp.currentEvent?.type
            UITestBreadcrumbs.record("sidebar selection \(store.selectedView) -> \(new), "
                + "event \(type.map { String(describing: $0) } ?? "none")")
            if store.isSearchActive {
                guard type == .leftMouseDown || type == .leftMouseUp || type == .keyDown else { return }
                store.goTo(new)
                return
            }
            store.selectedView = new
        })
    }
    @ObservedObject private var updates = UpdateChecker.shared
    @State private var viewToDelete: SavedView?
    /// Shared with the icon strip (`ContentView` owns it).
    @Environment(SidebarDisclosureModel.self) private var disclosure
    @State private var newLabel: NewLabelRequest?
    @AppStorage(SidebarDensity.storageKey) private var sidebarDensityRaw =
        SidebarDensity.comfortable.rawValue
    private var sidebarDensity: SidebarDensity { .from(raw: sidebarDensityRaw) }

    private var confirmingViewDeleteShown: Binding<Bool> {
        Binding(
            get: { viewToDelete != nil },
            set: { if !$0 { viewToDelete = nil } }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header: compose. (Search lives in the list column's top bar.)
            HStack(spacing: 6) {
                // The account switcher lives in the rail (AccountRail).
                Spacer(minLength: 0)
                Button {
                    store.openCompose(.init(replyTo: nil))
                } label: {
                    // Monochrome like the sidebar glyphs: a borderless
                    // button would otherwise take the accent colour.
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 15))
                        .foregroundStyle(.primary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .appShortcut(.compose)
                .help("Compose (\(AppShortcut.compose.glyphs) or \(store.keyBindings.displayKey(for: .compose)))")
                .accessibilityLabel("Compose")
                .accessibilityIdentifier("composeButton")
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            List(selection: selectedViewBinding) {
                // Gmail's system views, in Gmail's order unless dragged.
                Section {
                    ForEach(systemRows, id: \.self) { id in
                        systemRow(id)
                            .moveDisabled(id == SidebarSystemOrder.moreId)
                            .contextMenu {
                                Button("Reset Sidebar Order") {
                                    disclosure.setSystemOrder(nil, orderScope)
                                }
                                .disabled(disclosure.systemOrder(orderScope) == nil)
                            }
                    }
                    .onMove { from, to in
                        let moved = SidebarSystemOrder.move(
                            systemOrder, rows: systemRows, from: from, to: to)
                        if moved != systemOrder { disclosure.setSystemOrder(moved, orderScope) }
                    }
                }
                Section {
                    labelTrees
                } header: {
                    HStack {
                        Text("Labels")
                        Spacer()
                        Button {
                            newLabel = NewLabelRequest(
                                accountId: store.activeAccountId
                                    ?? (store.accounts.count == 1 ? store.accounts.first?.id : nil))
                        } label: {
                            // Gmail's "+": the glyph of the "Add view" row
                            // below (same style), in the neutral sidebar ink.
                            Image(systemName: "plus")
                                .mailIconStyle(selected: false)
                                // Layout height of a header line (the glyph
                                // may overflow it). No hit area outside the
                                // frame: one padded past it reached the label
                                // row below and covered its "⋮" in the UI test.
                                .frame(height: 16)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Create new label")
                        .accessibilityLabel("Create new label")
                        .accessibilityIdentifier("sidebar.labels.add")
                    }
                }
                Section("Views") {
                    ForEach(store.visibleSavedViews) { view in
                        sidebarItem(.saved(view.id ?? -1, view.name))
                            .contextMenu {
                                Button("Edit View…") { store.editingView = view }
                                Button("Delete View", role: .destructive) {
                                    viewToDelete = view
                                }
                            }
                    }
                    Button {
                        store.editingView = SavedView.empty()
                    } label: {
                        Label {
                            Text("Add view").mailRowFont()
                        } icon: {
                            Image(systemName: "plus")
                                .mailIconStyle(selected: false)
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.sidebar)
            // View ▸ Reset Sidebar Order: the sidebar being shown.
            .onChange(of: store.sidebarOrderResetToken) {
                disclosure.setSystemOrder(nil, orderScope)
            }
            .environment(\.defaultMinListRowHeight, sidebarDensity.minRowHeight)
            .modifier(SidebarListDensity(density: sidebarDensity))
            .scrollContentBackground(.hidden)
            // No scroller gutter beside the rows: the selection band reaches
            // the column's trailing edge. The list still scrolls by wheel,
            // trackpad and keyboard.
            .scrollIndicators(.never)
            // The list spans the column edge to edge: macOS 26 insets a
            // sidebar list by its safe area (CI: column x 64-313, before the 66 pt rail, list scroll
            // view x 72-312), and no row background can paint outside it.
            .ignoresSafeArea(.container, edges: .horizontal)

            Divider()
            if store.demoMode {
                HStack(spacing: 7) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 12))
                    Text("Demo inbox")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Button("Exit") { store.exitDemoMode() }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("exitDemoInbox")
                }
                .padding(.horizontal, 12).padding(.top, 8)
                .help("Fictional mail only — Gmail sync and sending are disabled")
            }
            if let release = updates.available {
                Button {
                    updates.openUpdate()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 12))
                        // Says "restart" up front: from here one click on a
                        // sidebar row installs and relaunches the app.
                        Text("Update to \(release.version) and restart")
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12).padding(.top, 8)
                .disabled(updates.activity != .idle)
                .help("Install DreaMail \(release.version) and relaunch")
            }
            // Settings moved to the account rail (AccountRail).
            Color.clear.frame(height: 8)
        }
        .background {
            // The selected row's band across the column, behind the list.
            ZStack {
                Color.mailSidebar
                // Into the column's safe-area margin like the colour above it
                // (CI, macOS 26.7.2: the column starts at x 64, the list at 72; before the 66 pt rail).
                // A click on the current row: back to the top, as Gmail.
                SidebarSelectionBand(accent: accent, onReselect: {
                    if let view = store.highlightedView { store.goTo(view) }
                })
                    .ignoresSafeArea(.container, edges: .horizontal)
            }
        }
        .background(HorizontalEdgeReader { if store.sidebarTrailingEdge != $0 { store.sidebarTrailingEdge = $0 } })
        .sheet(item: $newLabel) { request in
            NewLabelSheet(request: request)
        }
        .modifier(LabelMenuPresentation())
        .confirmationDialog(
            "Delete saved view?",
            isPresented: confirmingViewDeleteShown,
            presenting: viewToDelete
        ) { view in
            Button("Delete View", role: .destructive) {
                store.deleteView(view)
                viewToDelete = nil
            }
            Button("Cancel", role: .cancel) { viewToDelete = nil }
        } message: { view in
            Text("Delete \(view.name)? Its saved filters will be removed from this Mac.")
        }
    }


    /// Order, rows and counts of the system views, shared with the icon
    /// strip (`SidebarIconStrip`) so both list the same views.
    private var system: SidebarSystemRows { SidebarSystemRows(store: store, disclosure: disclosure) }
    private var orderScope: SidebarSystemOrder.Scope { system.scope }
    private var systemOrder: [String] { system.order }
    private var systemRows: [String] { system.rows }

    @ViewBuilder private func systemRow(_ id: String) -> some View {
        if id == SidebarSystemOrder.moreId {
            SidebarMoreToggle(open: disclosure.moreOpen, identifier: "sidebar.more") {
                disclosure.moreOpen.toggle()
            }
        } else if let view = SidebarSystemOrder.view(for: id) {
            sidebarItem(view, badge: system.badge(view))
        }
    }

    /// The labels of the account in scope; with every account in scope, one
    /// collapsible tree per account under its name and colored dot.
    @ViewBuilder private var labelTrees: some View {
        let onNewLabel: (NewLabelRequest) -> Void = { newLabel = $0 }
        if let account = store.activeAccountId {
            SidebarLabelTreeView(accountId: account, disclosure: disclosure,
                                 onNewLabel: onNewLabel)
        } else if store.accounts.count == 1, let only = store.accounts.first {
            SidebarLabelTreeView(accountId: only.id, disclosure: disclosure,
                                 onNewLabel: onNewLabel)
        } else {
            ForEach(store.accounts) { account in
                DisclosureGroup(isExpanded: Binding(
                    get: { disclosure.accountOpen(account.id) },
                    set: { disclosure.setAccountOpen(account.id, $0) })
                ) {
                    SidebarLabelTreeView(accountId: account.id, disclosure: disclosure,
                                         onNewLabel: onNewLabel)
                } label: {
                    SidebarAccountHeader(account: account)
                }
            }
        }
    }

    /// Sidebar row, Gmail-style: a monochrome outline glyph; the selected row
    /// gets the filled glyph, a darker tint and a bold title.
    private func sidebarItem(_ view: MailboxView, badge: Int? = nil) -> some View {
        // List(selection:) only fires onChange when the value *changes*, so
        // re-clicking the already-selected row (e.g. Inbox while a committed
        // `/` search is active) would otherwise be a no-op — same shape as the
        // original gi bug. Only install the reselect gesture for hit-testing
        // when this row is already selected (GestureMask.subviews otherwise):
        // a permanent TapGesture on every row steals List selection on macOS
        // (same class as ThreadListView's selected-only open overlay). Keep
        // one view identity (no if/else branch) so selection flips don't
        // rebuild the row. `.tag` stays outermost so List(selection:) sees it.
        let reselect = ListReselectPolicy.mountsHandler(
            row: Optional(view), selected: store.highlightedView)
        let selected = store.highlightedView == view
        // Explicit icon and title styles: the sidebar list style would
        // otherwise draw the glyph large and light, and tint the selected
        // row's glyph with the accent (see `mailIcon`, `MailIconMetrics`).
        return Label {
            Text(view.title)
                .fontWeight(selected ? .semibold : .regular)
                .mailRowTitleStyle()
        } icon: {
            Image(systemName: view.icon(selected: selected))
                .mailIconStyle(selected: selected)
        }
        .listItemTint(.monochrome)
        .modifier(SidebarCount(count: badge ?? 0, selected: selected,
                               painted: accent.paintsSelection || selected))
        .environment(\.sidebarRowSelected, selected)
        .accessibilityIdentifier(sidebarAccessibilityID(for: view))
        .accessibilityValue(selected ? "Selected" : "")
        // The selection band in the custom accent (`AccentSelectionBackground`).
        .listRowBackground(AccentSelectionBackground.sidebar(selected: selected, accent: accent))
        .simultaneousGesture(
            TapGesture().onEnded { store.goTo(view) },
            including: reselect ? .gesture : .subviews)
        .tag(view)
    }

    /// Stable id for UI tests / a11y (e.g. `sidebar.inbox`, `sidebar.sent`).
    private func sidebarAccessibilityID(for view: MailboxView) -> String {
        switch view {
        case .account(let email): return "sidebar.account.\(email)"
        case .scheduled: return "sidebar.scheduled"
        case .outbox: return "sidebar.outbox"
        case .saved(let id, _): return "sidebar.saved.\(id)"
        case .label(let account, let labelId, _):
            return "sidebar.label.\(account).\(labelId)"
        default:
            if let key = view.prefsKey { return "sidebar.\(key)" }
            return "sidebar.\(view.title)"
        }
    }
}


/// A sidebar row's count, hidden at zero. Without a painted selection it
/// is exactly the old `.badge(Int)`; on a selection the app paints the
/// number takes the selection ink (`SidebarBadgeStyle`).
///
/// In a Compact sidebar the count keeps the small row's own size, unlike the
/// title: a larger font in the badge (drawn by AppKit in a constraint-based
/// view of its own) is taller than the small row, and on a 1x display its
/// layout never settled once the list scrolled to its end: the app froze,
/// then AppKit's layout-loop guard (`_postWindowNeedsUpdateConstraints`)
/// stopped it (CI runs 47884583396, 47894905436; locally at 1x, 3 of 3).
struct SidebarCount: ViewModifier {
    let count: Int
    let selected: Bool
    let painted: Bool

    func body(content: Content) -> some View {
        if painted {
            content.badge(count > 0 ? Text("\(count)").foregroundStyle(SidebarBadgeStyle(selected: selected)) : nil)
        } else {
            content.badge(count)
        }
    }
}

/// Measures the panel's natural content height so the floating panel can hug
/// its rows (instead of ScrollView greedily claiming its full max height and
/// leaving dead space below the last row).
private struct SearchPanelContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Command-K-style search results panel. Floats under the field in the list
/// column's top bar (see `ListSearchToolbar`), over the message list. Shows recent searches when the query is
/// empty; otherwise, as Gmail web: the chips (Has attachment, Last 7 days,
/// From me), the operator and label completions (`SearchCompletion`),
/// Contacts, Threads, and last "All search results for …". That last row
/// is highlight 0, so Enter searches what was typed until ↓ picks a row.
/// ↑/↓/Enter come in from the global key monitor via searchHighlight /
/// searchActivateToken, so the flow is fully keyboard-driven after `/`.
struct SearchResultsPanel: View {
    @Environment(\.mailAccent) private var accent
    @Environment(MailStore.self) var store
    // Live thread matches; refreshed as the query changes.
    @State private var threadPreview: [MailThread] = []
    // Contact matches for the current query — @State so we filter once per
    // keystroke, not on every SwiftUI body/layout pass (was a major / jank source).
    @State private var contactPreview: [MailStore.Contact] = []
    // Natural content height, so the panel caps+scrolls at 460 but otherwise
    // shrinks to fit. Defaults to the cap so the first frame isn't collapsed.
    @State private var contentHeight: CGFloat = 460
    // Debounced, off-main FTS lookup for the live preview.
    @State private var previewTask: Task<Void, Never>?

    /// Everything the highlight can land on, in display order.
    private enum Row {
        case viewAll
        case suggestion(SearchCompletion.Suggestion)
        case contact(MailStore.Contact)
        case thread(MailThread)
        case recent(String)
    }

    private var trimmedSearch: String {
        store.searchText.trimmingCharacters(in: .whitespaces)
    }

    private var visibleRecentSearches: [String] {
        guard !trimmedSearch.isEmpty else { return store.recentSearches }
        return store.recentSearches.filter {
            $0.range(of: trimmedSearch, options: .caseInsensitive) != nil
                && $0.caseInsensitiveCompare(trimmedSearch) != .orderedSame
        }
    }

    /// Contacts shown in the panel: matches while typing, top senders when the
    /// query is empty (so `/` opens a full panel immediately).
    private var shownContacts: [MailStore.Contact] {
        trimmedSearch.isEmpty
            ? Array((store.activeAccountId.map { store.contactsByAccount[$0] ?? [] } ?? store.contacts).prefix(3))
            : contactPreview
    }

    private var rows: [Row] {
        let base = trimmedSearch.isEmpty
            ? visibleRecentSearches.map { Row.recent($0) }
            : [Row.viewAll] + store.searchCompletion.suggestions.map { Row.suggestion($0) }
        return base
            + shownContacts.map { .contact($0) }
            + threadPreview.map { .thread($0) }
    }

    /// Index where the Contacts section starts (recents, or view-all and
    /// the completions, precede it).
    private var contactsStart: Int {
        trimmedSearch.isEmpty ? visibleRecentSearches.count : 1 + store.searchCompletion.suggestions.count
    }

    /// The store's raw highlight, clamped to what's actually on screen.
    private var highlight: Int { min(store.searchHighlight, max(rows.count - 1, 0)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if trimmedSearch.isEmpty {
                            recentsSection
                        } else {
                            chipsRow
                            ForEach(Array(store.searchCompletion.suggestions.enumerated()), id: \.element.text) { i, suggestion in
                                suggestionRow(suggestion, index: 1 + i).id(1 + i)
                            }
                        }
                        if !shownContacts.isEmpty {
                            sectionHeader("Contacts")
                            ForEach(Array(shownContacts.enumerated()), id: \.element.id) { i, contact in
                                contactRow(contact, index: contactsStart + i).id(contactsStart + i)
                            }
                        }
                        if !threadPreview.isEmpty {
                            sectionHeader("Threads")
                            ForEach(Array(threadPreview.enumerated()), id: \.element.id) { i, thread in
                                threadRow(thread, index: contactsStart + shownContacts.count + i)
                                    .id(contactsStart + shownContacts.count + i)
                            }
                        }
                        if !trimmedSearch.isEmpty, shownContacts.isEmpty, threadPreview.isEmpty {
                            Text("No contacts or threads match")
                                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                                .padding(.horizontal, 12).padding(.vertical, 10)
                        }
                        if !trimmedSearch.isEmpty {
                            Divider().padding(.vertical, 3)
                            viewAllResultsRow(index: 0).id(0)
                        }
                    }
                    .padding(.vertical, 5)
                    .background(GeometryReader { geo in
                        Color.clear.preference(key: SearchPanelContentHeightKey.self,
                                               value: geo.size.height)
                    })
                }
                // Hug the content, but cap (and scroll) at 460.
                .frame(height: min(contentHeight, 460))
                .onPreferenceChange(SearchPanelContentHeightKey.self) { contentHeight = $0 }
                // Keyboard highlight: clamp over-scrolled ↓ presses back to the
                // last row (like LabelPicker) and keep the row visible.
                .onChange(of: store.searchHighlight) {
                    if store.searchHighlight >= rows.count {
                        store.searchHighlight = max(rows.count - 1, 0)
                    }
                    proxy.scrollTo(highlight)
                }
            }
        }
        // Solid white in the light theme, as Gmail and the other popups (#368).
        .background(Color.mailContent, in: RoundedRectangle(cornerRadius: PMRadius.md + 2))
        .pmCardElevation(cornerRadius: PMRadius.md + 2, intense: true)
        .onAppear {
            store.searchHighlight = 0
            refreshThreadPreview()
        }
        .onDisappear {
            previewTask?.cancel()
            store.searchCompletion = SearchCompletion.Result()
        }
        .onChange(of: store.searchText) {
            store.searchHighlight = 0
            refreshThreadPreview()
        }
        // Contact mining can finish after the panel opened with a typed query;
        // re-filter so matches aren't stuck empty until the next keystroke.
        // An account switch with the panel open re-scopes contacts and threads.
        .onChange(of: store.activeAccountId) { refreshThreadPreview() }
        .onChange(of: store.contacts) {
            guard !trimmedSearch.isEmpty else { return }
            contactPreview = store.contactSuggestions(for: trimmedSearch, accountId: store.activeAccountId)
        }
        // The empty-query "latest threads" must track the list (it can reload
        // right after ✕ clears a committed search, in either observer order).
        .onChange(of: store.threads) { if trimmedSearch.isEmpty { refreshThreadPreview() } }
        // Enter from the key monitor: run whatever is highlighted.
        .onChange(of: store.searchActivateToken) { activate(rows[safe: highlight]) }
    }

    private func activate(_ row: Row?) {
        switch row {
        case .viewAll:
            runFullSearch(store.searchText)
        case .suggestion(let suggestion):
            applySuggestion(suggestion)
        case .contact(let contact):
            runFullSearch("from:\(contact.email)")
        case .thread(let thread):
            openThread(thread)
        case .recent(let query):
            runFullSearch(query)
        case nil:
            // Nothing to act on (e.g. empty recents) — just close the panel.
            store.dismissSearchPanel()
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    private func rowBackground(_ index: Int) -> some View {
        (index == highlight ? accent.fill.opacity(0.18) : Color.clear)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold)).kerning(0.4)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 3)
    }

    /// Gmail's chips: each adds its term to the query and searches.
    private var chipsRow: some View {
        HStack(spacing: 6) {
            ForEach(SearchCompletion.chips, id: \.term) { chip in
                Button { runFullSearch(SearchCompletion.adding(chip.term, to: store.searchText)) } label: {
                    Text(chip.label)
                        .font(.system(size: 12))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.45)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Search \(chip.term)")
                .accessibilityIdentifier("searchChip.\(chip.term)")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.top, 5).padding(.bottom, 5)
    }

    /// An operator or label completion: the typed part bold, the rest normal.
    private func suggestionRow(_ suggestion: SearchCompletion.Suggestion, index: Int) -> some View {
        var text = AttributedString(suggestion.text)
        if let r = SearchCompletion.boldRange(of: store.searchCompletion.typed, in: suggestion.text),
           let lower = AttributedString.Index(r.lowerBound, within: text),
           let upper = AttributedString.Index(r.upperBound, within: text) {
            text[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
        }
        let icon: String
        switch suggestion.kind {
        case .label: icon = "tag"
        case .contact: icon = "person"
        case .op: icon = "magnifyingglass"
        }
        return Button { applySuggestion(suggestion) } label: {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 20)
                Text(text).font(.system(size: 13)).lineLimit(1)
                if !suggestion.detail.isEmpty {
                    Text(suggestion.detail)
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(rowBackground(index))
        .onHover { if $0 { store.searchHighlight = index } }
        .accessibilityIdentifier("searchSuggestion.operator.\(suggestion.text)")
    }

    /// A bare operator (`from:`) goes into the field to be finished; a whole
    /// term (`label:unread`) is searched, as Gmail.
    private func applySuggestion(_ suggestion: SearchCompletion.Suggestion) {
        let text = store.searchText
        let applied = SearchCompletion.accept(suggestion, in: text, caret: text.utf16.count).text
        if suggestion.text.hasSuffix(":") {
            store.searchText = applied
            // A click can take the field's focus; Enter leaves it there.
            if !(NSApp.keyWindow?.firstResponder is NSTextView) { store.searchFocusToken += 1 }
        } else {
            runFullSearch(applied)
        }
    }

    private func viewAllResultsRow(index: Int) -> some View {
        Button { runFullSearch(store.searchText) } label: {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").font(.system(size: 13)).frame(width: 20)
                Text("All search results for \u{201C}\(trimmedSearch)\u{201D}").lineLimit(1)
                Spacer(minLength: 4)
                Text("Press ENTER").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .font(.system(size: 13.5))
            .padding(.horizontal, 12).padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(rowBackground(index))
        .onHover { if $0 { store.searchHighlight = index } }
    }

    private func contactRow(_ contact: MailStore.Contact, index: Int) -> some View {
        Button {
            // Jump to everything from this person.
            runFullSearch("from:\(contact.email)")
        } label: {
            HStack(spacing: 9) {
                avatar(for: contact.name.isEmpty ? contact.email : contact.name)
                VStack(alignment: .leading, spacing: 1) {
                    Text(contact.name.isEmpty ? contact.email : contact.name)
                        .font(.system(size: 13)).lineLimit(1)
                    if !contact.name.isEmpty {
                        Text(contact.email)
                            .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(rowBackground(index))
        .onHover { if $0 { store.searchHighlight = index } }
    }

    private func threadRow(_ thread: MailThread, index: Int) -> some View {
        Button { openThread(thread) } label: {
            HStack(spacing: 9) {
                Image(systemName: "envelope")
                    .font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(typedWordsBold(thread.subject.isEmpty ? "(no subject)" : thread.subject))
                        .font(.system(size: 13, weight: thread.isUnread ? .semibold : .regular))
                        .lineLimit(1)
                    Text(thread.participants.isEmpty ? thread.snippet : thread.participants)
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if thread.hasAttachment {
                    Image(systemName: "paperclip")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .accessibilityLabel("Has attachment")
                }
                Text(thread.lastDate, format: thread.lastDate.threadListFormat)
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(rowBackground(index))
        .onHover { if $0 { store.searchHighlight = index } }
    }

    /// The subject with each typed word bold (Gmail's match highlight);
    /// operators and `OR` / `AND` are not words of the subject.
    private func typedWordsBold(_ subject: String) -> AttributedString {
        var text = AttributedString(subject)
        for word in trimmedSearch.split(separator: " ") where !word.contains(":") && word != "OR" && word != "AND" {
            var from = text.startIndex
            while let r = text[from...].range(of: word, options: .caseInsensitive) {
                text[r].inlinePresentationIntent = .stronglyEmphasized
                from = r.upperBound
            }
        }
        return text
    }

    private func avatar(for label: String) -> some View {
        let initial = label.first.map { String($0).uppercased() } ?? "?"
        return Circle()
            .fill(Color.secondary.opacity(0.25))
            .frame(width: 24, height: 24)
            .overlay(Text(initial).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary))
    }

    private var recentsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            if visibleRecentSearches.isEmpty {
                // Nothing yet — the Contacts/Threads sections below still fill
                // the panel, so no placeholder needed beyond a search hint.
                Text("Search — from: to: subject: label: is:unread …")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 8)
            } else {
                HStack {
                    Text("RECENT SEARCHES")
                        .font(.system(size: 10, weight: .semibold)).kerning(0.4)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear") { store.clearRecentSearches() }
                        .buttonStyle(.plain).font(.system(size: 11))
                        .foregroundStyle(.secondary).help("Clear search history")
                }
                .padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 3)
                ForEach(Array(visibleRecentSearches.enumerated()), id: \.element) { i, query in
                    Button { runFullSearch(query) } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 20)
                            Text(query).font(.system(size: 13)).lineLimit(1)
                            Spacer(minLength: 4)
                            Button { store.removeRecentSearch(query) } label: {
                                Image(systemName: "xmark").font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain).help("Remove from history")
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(rowBackground(i))
                    .onHover { if $0 { store.searchHighlight = i } }
                    .id(i)
                }
                .padding(.bottom, 5)
            }
        }
    }

    private func openThread(_ thread: MailThread) {
        // Commit the query so the list shows matching results, then select
        // this thread (pinned into `threads` immediately so the reading pane
        // can resolve it while the async reload finishes).
        if !trimmedSearch.isEmpty { store.commitSearch(trimmedSearch) }
        store.openThread(thread)
        store.dismissSearchPanel()
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    /// Commit the search to the thread list and hand focus back to it.
    private func runFullSearch(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        store.commitSearch(q)
        store.dismissSearchPanel()
        NSApp.keyWindow?.makeFirstResponder(nil)
        if store.selectedThreadId == nil { store.moveSelection(1) }
    }

    private func refreshThreadPreview() {
        previewTask?.cancel()
        let q = trimmedSearch
        // Completions: in-memory, once per keystroke (not in `body`).
        store.searchCompletion = store.completeSearch(store.searchText, caret: store.searchText.utf16.count)
        // Empty query: latest threads from the current list, so `/` opens a
        // full panel right away — instant, straight from memory.
        if q.isEmpty {
            contactPreview = []
            threadPreview = Array(store.threads.prefix(4))
            return
        }
        // Contacts: in-memory, update immediately once per keystroke (not in
        // `body`). Threads: debounce, then FTS off the main thread. Keep the
        // previous thread rows until the new ones arrive (no flicker).
        contactPreview = store.contactSuggestions(for: q, accountId: store.activeAccountId)
        // Short queries skip FTS (too broad); clear stale multi-char results.
        if q.count < ThreadTypeahead.minimumQueryLength {
            threadPreview = []
            return
        }
        previewTask = Task {
            // 80ms feels snappier than 120ms once the FTS path is a single
            // limited JOIN; still coalesces fast typists.
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            let matches = await store.threadSuggestions(for: q)
            guard !Task.isCancelled else { return }
            threadPreview = matches
        }
    }
}

/// Hides the toolbar's separator items (`NSSeparatorToolbarItemView`):
/// AppKit draws one for the list/reading-pane split, 7.5 pt right of the
/// divider (CI) and visibly off it on the owner's Mac. The column's own
/// divider already marks the split below the toolbar. Re-applied when the
/// toolbar adds items and when the window resizes.
struct ToolbarSeparatorHider: NSViewRepresentable {
    func makeNSView(context: Context) -> HiderView { HiderView() }
    func updateNSView(_ view: HiderView, context: Context) { view.hideSoon() }

    final class HiderView: NSView {
        private var observers: [NSObjectProtocol] = []
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            var names: [(Notification.Name, Any?)] = [(NSWindow.didResizeNotification, window),
                                                      (NSWindow.didBecomeKeyNotification, window)]
            if let toolbar = window.toolbar { names.append((NSToolbar.willAddItemNotification, toolbar)) }
            for (name, object) in names {
                observers.append(NotificationCenter.default.addObserver(
                    forName: name, object: object, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.hideSoon() }
                })
            }
            hideSoon()
        }

        /// Now and again a moment later: the toolbar lays new items out
        /// after the change that added them.
        func hideSoon() {
            DispatchQueue.main.async { [weak self] in self?.hide() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.hide() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.hide() }
        }

        /// Walks everything around the window's content (title bar,
        /// toolbar: their class names differ between macOS versions; the
        /// fix for NSSeparatorToolbarItemView on macOS 26 did not hold on
        /// macOS 27) and hides thin vertical separator views. A horizontal
        /// separator (under the toolbar) is wider than tall and stays.
        private func hide() {
            guard let window, let content = window.contentView,
                  let frameView = content.superview else { return }
            func visit(_ v: NSView) {
                if v === content { return }
                let size = v.frame.size
                if !v.isHidden, size.width <= 2, size.height >= 8,
                   String(describing: type(of: v)).contains("Separator") {
                    v.isHidden = true
                }
                v.subviews.forEach(visit)
            }
            visit(frameView)
        }
    }
}

// MARK: - Calendar side panel (DEC-111, behind DREAMAIL_CALENDAR)

/// The panel sits inside the window's last column, below its toolbar, so its
/// toggle never moves. Opening never changes the layout mode (its width is
/// not taken off `MailLayout.modeWidth`) and never the sidebar: with three
/// panes the width comes from the list and the conversation in proportion,
/// by moving divider 1 only (`SplitColumns`); closing gives it back. Where
/// they cannot give 340 pt above their minimums, or below a 900 pt window,
/// the panel overlays the column and nothing is resized
/// (`CalendarPanelLayout`, §8.2 of `docs/calendar-side-panel-analysis.md`).
private extension ContentView {

    /// The layout on screen: the centre peek keeps the list layout under
    /// its card.
    var calendarShownLayout: MailLayoutMode {
        centerPeekThreads && layoutMode == .threadFocus ? .list : layoutMode
    }

    /// The narrowest the column's own content may get beside a pushed
    /// panel: the list with the list only, else the conversation. Split
    /// compose fills its column with the card: the panel only overlays
    /// there, in room the card leaves it (`calendarInset`).
    var calendarContentMin: CGFloat {
        if splitComposeActive { return .infinity }
        return calendarShownLayout == .list
            ? CalendarPanelLayout.listMinWidth : CalendarPanelLayout.paneMinWidth
    }

    /// The last column's content with the panel beside it (pushed) or over
    /// its trailing side (overlay). With the switch off, the content alone.
    @ViewBuilder
    func calendarColumn<Content: View>(_ content: Content) -> some View {
        if CalendarFeatures.isEnabled {
            // One panel view in both placements, so switching between them
            // keeps its state (the day shown); pushed, the content is laid
            // out narrower by the panel's width. The panel never counts
            // towards the column's minimum (`CalendarColumnLayout`): a fixed
            // reserve did, and a window shrink then took the sidebar's width.
            CalendarColumnLayout(panelWidth: calendarPushedWidth) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .trailing) {
                if let placement = calendarPlacement {
                    calendarPanel(width: calendarDrag?.width ?? placement.width,
                                  pushed: placement.isPushed)
                        // A shadow only where it lies over the content.
                        .shadow(color: placement.isPushed ? .clear : .black.opacity(0.2),
                                radius: placement.isPushed ? 0 : 12, x: placement.isPushed ? 0 : -2)
                }
            }
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { calendarColumnWidth = geo.size.width }
                        .onChange(of: geo.size.width) { calendarColumnResized(geo.size.width) }
                }
                .accessibilityHidden(true)
            )
        } else {
            content
        }
    }

    func calendarPanel(width: CGFloat, pushed: Bool) -> some View {
        HStack(spacing: 0) {
            Divider()
            // The demo's calendars come from its own integration, over a
            // fake transport and an in-memory database: never the network.
            CalendarPanelView(integration: store.calendarPanelIntegration,
                              accountIds: store.accounts.map(\.id), scope: store.activeAccountId,
                              offline: store.isOffline, pushed: pushed,
                              onClose: { calendarShown = false },
                              defaultAccountId: store.selectedThread?.accountId)
        }
        .overlay(alignment: .bottomLeading) {
            if UITestCalendarProbe.isOn {
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityLabel(calendarProbe)
                    .accessibilityIdentifier("calendarPanelProbe")
            }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .leading) {
            CalendarPanelResizeHandle(
                onChanged: { translation in
                    let start = calendarDrag?.start ?? width
                    let dragged = CalendarPanelLayout.draggedWidth(
                        start: start, translation: translation, column: calendarColumnWidth,
                        contentMin: calendarContentMin, pushed: pushed)
                    calendarDrag = (start, dragged)
                },
                onEnded: { calendarResizeEnded() })
        }
    }

    /// What the column's content leaves the panel: its width when pushed.
    var calendarPushedWidth: CGFloat {
        guard case .pushed(let width)? = calendarPlacement else { return 0 }
        return calendarDrag?.width ?? width
    }

    /// The panel's width while it is open (0 closed): the panel always sits
    /// at the window's trailing side.
    var calendarInset: CGFloat {
        guard let placement = calendarPlacement else { return 0 }
        return calendarDrag?.width ?? placement.width
    }

    /// What the compose card leaves for the panel, as it does for Ask AI.
    /// Not for an inline card: it is pinned to the conversation, whose frame
    /// already excludes a pushed panel.
    var calendarComposeInset: CGFloat {
        if let request = store.composeRequest, !store.composeMinimized,
           ComposePlacement.resolvedPresentation(request.presentation,
                                                 paneHeight: readingPaneFrame.height) == .inline {
            return 0
        }
        return calendarInset
    }

    /// `interactionLayer` with the panel's hooks: open and close follow the
    /// stored flag, Ask AI and Calendar close each other.
    var calendarLayer: some View {
        interactionLayer
            .onChange(of: calendarShown) { calendarShownChanged() }
            .onChange(of: store.showAskAI) {
                guard store.showAskAI else { return }
                let keep = CalendarPanelLayout.sidePanels(
                    opening: .askAI, calendar: calendarShown, askAI: true).calendar
                guard calendarShown, !keep else { calendarShown = keep; return }
                // The panel's editor with changes: asked first; kept, Ask AI
                // does not open.
                CalendarPanelCloseGuard.shared.close({ calendarShown = false },
                                                     onKeep: { store.showAskAI = false })
            }
            // A new layout (mode, peek, split compose) is a new column: the
            // panel is placed again in it.
            .onChange(of: calendarShownLayout) { calendarReplace() }
            .onChange(of: splitComposeActive) { calendarReplace() }
            .onAppear {
                guard CalendarFeatures.isEnabled, calendarShown else { return }
                // Open where it was left, once the columns have their widths.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { openCalendarPanel() }
            }
            // On quit, the list gets its width back, so the split view saves
            // the columns as without the panel and the next launch does not
            // take the width twice.
            .onReceive(NotificationCenter.default.publisher(
                for: NSApplication.willTerminateNotification)) { _ in
                giveBackCalendarWidth()
            }
    }

    func calendarShownChanged() {
        guard CalendarFeatures.isEnabled else { return }
        if calendarShown {
            let askAIWasOpen = store.showAskAI
            if askAIWasOpen {
                store.showAskAI = CalendarPanelLayout.sidePanels(
                    opening: .calendar, calendar: true, askAI: true).askAI
            }
            // Never inside the click or key event's own pass, and after Ask
            // AI's width has gone back to the mailbox.
            DispatchQueue.main.asyncAfter(deadline: .now() + (askAIWasOpen ? 0.25 : 0)) {
                openCalendarPanel()
            }
        } else {
            // A delete waiting out its Undo notice goes now, as Gmail's.
            store.sendCalendarUndo()
            DispatchQueue.main.async { closeCalendarPanel() }
        }
    }

    /// True while a mouse button is down: a window-resize, divider or edge
    /// drag. Divider 1 never moves then.
    var mouseIsDown: Bool { NSEvent.pressedMouseButtons & 1 != 0 }

    func openCalendarPanel() {
        guard CalendarFeatures.isEnabled, calendarShown, calendarPlacement == nil else { return }
        guard !mouseIsDown else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { openCalendarPanel() }
            return
        }
        let stored = CalendarPanelLayout.clampedWidth(calendarStoredWidth)
        if UITestCalendarProbe.isOn { calendarProbe = "" }
        let opening: CalendarPanelLayout.Opening
        if calendarShownLayout == .threePane, !splitComposeActive {
            guard let widths = splitColumns.widths() else {
                // The split view was not found: overlay, move nothing.
                calendarPlacement = .overlay(width: CalendarPanelLayout.overlayWidth(
                    stored, column: calendarColumnWidth))
                return
            }
            opening = CalendarPanelLayout.opening(
                list: widths.list, pane: calendarColumnWidth, stored: stored,
                listMin: CalendarPanelLayout.listMinWidth, paneMin: CalendarPanelLayout.paneMinWidth,
                column: calendarColumnWidth, hostWidth: calendarHostWidth)
            settleCalendarColumns()
            let listBefore = widths.list
            splitColumns.listGave = splitColumns.moveListDivider(by: opening.listGives)
            if UITestCalendarProbe.isOn {
                calendarProbe = "before list \(listBefore) column \(calendarColumnWidth) moved \(splitColumns.listGave) "
            }
        } else {
            // One content column: the panel takes its width from it alone.
            opening = CalendarPanelLayout.opening(
                list: calendarColumnWidth, pane: 0, stored: stored,
                listMin: calendarContentMin, paneMin: 0,
                column: calendarColumnWidth, hostWidth: calendarHostWidth)
        }
        calendarPlacement = opening.placement
        if UITestCalendarProbe.isOn {
            calendarProbe += "after list \(splitColumns.widths()?.list ?? -1) column \(calendarColumnWidth) "
                + "host \(calendarHostWidth) paneMin \(CalendarPanelLayout.paneMinWidth) "
                + "layout \(calendarShownLayout) gives \(opening.listGives) -> \(opening.placement)"
        }
    }

    func closeCalendarPanel() {
        guard !calendarShown, calendarPlacement != nil else { return }
        giveBackCalendarWidth()
        calendarPlacement = nil
        calendarDrag = nil
    }

    /// With three panes, whatever the list gave goes back to it. Still
    /// pushed: the panel's width, in the proportion the list and the
    /// conversation have now. Turned into an overlay since: what the list
    /// gave, as it was (the conversation took the rest of the shrink).
    func giveBackCalendarWidth() {
        guard splitColumns.listGave != 0, calendarShownLayout == .threePane, !splitComposeActive,
              let widths = splitColumns.widths() else { return }
        let gets: CGFloat
        if case .pushed(let width)? = calendarPlacement,
           abs(widths.list - (splitColumns.listAfterMove ?? widths.list)) >= 1 {
            // The user dragged meanwhile: in the proportion they left.
            gets = CalendarPanelLayout.share(width, list: widths.list, pane: calendarColumnWidth - width)
        } else {
            // Nobody dragged (or an overlay): exactly what the list gave.
            gets = splitColumns.listGave
        }
        settleCalendarColumns()
        splitColumns.moveListDivider(by: -gets)
        splitColumns.listGave = 0
    }

    /// The layout changed under an open panel: place it again. A three-pane
    /// split that goes away has already had the list's width given back
    /// (`SplitColumns.giveBack`).
    func calendarReplace() {
        guard CalendarFeatures.isEnabled, calendarShown else { return }
        calendarPlacement = nil
        calendarDrag = nil
        // Once the new columns have their widths.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { openCalendarPanel() }
    }

    func calendarColumnResized(_ width: CGFloat) {
        calendarColumnWidth = width
        // An overlay keeps to its column (the column less 40 pt at most),
        // up to the stored width, as the column narrows or widens.
        if case .overlay(let current)? = calendarPlacement, calendarDrag == nil {
            let fitted = CalendarPanelLayout.overlayWidth(
                CalendarPanelLayout.clampedWidth(calendarStoredWidth), column: width)
            if fitted != current { calendarPlacement = .overlay(width: fitted) }
        }
        checkCalendarOverlay()
    }

    func calendarHostResized(_ width: CGFloat) {
        calendarHostWidth = width
        checkCalendarOverlay()
    }

    /// The window shrank, or a divider was dragged, under a pushed panel, and
    /// the conversation would go below its minimum (or the window below
    /// 900 pt): the panel lies over it instead of squeezing it or the
    /// sidebar. Only once the mouse is up, never in the middle of a drag;
    /// what the list gave is kept for the close (`giveBackCalendarWidth`).
    func checkCalendarOverlay() {
        guard case .pushed(let panel)? = calendarPlacement, calendarDrag == nil, !calendarSettling,
              CalendarPanelLayout.needsOverlay(column: calendarColumnWidth, panel: panel,
                                               contentMin: calendarContentMin)
                || calendarHostWidth < CalendarPanelLayout.minHostWidth else { return }
        guard !mouseIsDown else {
            guard !calendarOverlayCheckPending else { return }
            calendarOverlayCheckPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                calendarOverlayCheckPending = false
                checkCalendarOverlay()
            }
            return
        }
        calendarPlacement = .overlay(width: CalendarPanelLayout.overlayWidth(
            panel, column: calendarColumnWidth))
    }

    /// The panel's edge was let go: keep the width, and with three panes let
    /// the list take its share of the change, as on opening.
    func calendarResizeEnded() {
        guard let drag = calendarDrag, let placement = calendarPlacement else {
            calendarDrag = nil
            return
        }
        calendarStoredWidth = Double(drag.width)
        let delta = drag.width - drag.start
        if placement.isPushed {
            calendarPlacement = .pushed(width: drag.width)
            if calendarShownLayout == .threePane, !splitComposeActive,
               let widths = splitColumns.widths() {
                // The conversation took the change during the drag.
                let gives = CalendarPanelLayout.share(
                    delta, list: widths.list, pane: calendarColumnWidth - drag.start,
                    listRoom: max(0, widths.list - CalendarPanelLayout.listMinWidth))
                settleCalendarColumns()
                // After the mouse-up's own pass, never during the drag.
                DispatchQueue.main.async {
                    splitColumns.listGave += splitColumns.moveListDivider(by: gives)
                }
            }
        } else {
            calendarPlacement = .overlay(width: drag.width)
        }
        calendarDrag = nil
    }

    /// For a moment after divider 1 moved, a column measurement may be half
    /// updated: no switch to overlay from it. The latest move counts.
    func settleCalendarColumns() {
        calendarSettleGeneration += 1
        let generation = calendarSettleGeneration
        calendarSettling = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if calendarSettleGeneration == generation { calendarSettling = false }
        }
    }
}
