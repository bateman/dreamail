import AppKit
import Combine
import SwiftUI

enum GroupBy: String, CaseIterable {
    case date, starred, important, sender, label, unread, aiCategory

    var title: String {
        switch self {
        case .date: return "Date"
        case .starred: return "Starred"
        case .important: return "Important"
        case .sender: return "Email or domain"
        case .label: return "Labels"
        case .unread: return "Unread"
        case .aiCategory: return "AI category"
        }
    }

    var icon: String {
        switch self {
        case .date: return "calendar"
        case .starred: return "star"
        case .important: return "exclamationmark.circle"
        case .sender: return "at"
        case .label: return "tag"
        case .unread: return "envelope.badge"
        case .aiCategory: return "sparkles"
        }
    }

    /// Grouping by AI category exists only with the AI features on.
    static var offered: [GroupBy] {
        allCases.filter { $0 != .aiCategory || AIFeatures.isEnabled }
    }

    /// The stored choice, or `.date` when this build does not offer it.
    static func resolved(_ raw: String) -> GroupBy {
        let stored = GroupBy(rawValue: raw) ?? .date
        return offered.contains(stored) ? stored : .date
    }
}

struct ThreadListView: View {
    @Environment(MailStore.self) var store
    // Deliberately no `ListFocusState` here. `ObservableObject` invalidation
    // is per object, so observing it re-ran this whole body on every ↓ / j:
    // every row model, every context menu, and a dozen `onChange` equality
    // checks (including the full `[MailThread]`). Focus is read only by
    // `ThreadSelectionList` (the List's selection binding) and by one
    // `FocusedThreadRow` per row.
    @AppStorage("groupBy") private var groupByRaw = GroupBy.date.rawValue
    @AppStorage("fontScale") private var fontScale = 1.0
    @AppStorage("priorityMode") private var priorityModeRaw = PrioritySplit.Mode.starred.rawValue
    @AppStorage("vipAlwaysPins") private var vipAlwaysPins = true
    /// 0 = all starred; default 7 = only pin threads from the last week.
    @AppStorage("priorityWindowDays") private var priorityWindowDays = 7
    /// Cap on Priority section size; 0 = no limit. Default 10.
    @AppStorage("priorityMaxCount") private var priorityMaxCount = 10

    private var groupBy: GroupBy { GroupBy.resolved(groupByRaw) }

    private var groupedThreadCount: Int {
        grouped.reduce(0) { $0 + $1.1.count }
    }

    /// Compared with the view's opening chips (which include a saved
    /// category pick), not the bare defaults, so a saved pick is not a filter.
    private var filtersAreActive: Bool {
        store.chips != FilterChips.initial(for: store.selectedView)
    }

    /// Only the very first sync shows a spinner. Background passes run every
    /// minute and must not flicker an empty Trash or hide search actions.
    private var isFirstSyncRunning: Bool {
        !store.syncStatus.isEmpty && store.accounts.contains { $0.historyId == nil }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !store.committedSearch.trimmingCharacters(in: .whitespaces).isEmpty {
            ContentUnavailableView {
                Label("No local matches", systemImage: "magnifyingglass")
            } description: {
                Text("Nothing cached matches “\(store.committedSearch)”. Older mail may still be on Gmail.")
            } actions: {
                Button { store.searchAllGmail() } label: {
                    Label(store.serverSearching ? "Searching…" : "Search all of Gmail",
                          systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.serverSearching)
            }
        } else if filtersAreActive {
            ContentUnavailableView {
                Label("No conversations match these filters", systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                Button("Clear filters") { store.resetChips() }
                .buttonStyle(.borderedProminent)
            }
        } else if store.accounts.isEmpty {
            ContentUnavailableView(
                "No accounts connected",
                systemImage: "person.crop.circle.badge.plus",
                description: Text("Add a Google account from the account menu to get started.")
            )
        } else if isFirstSyncRunning {
            VStack(spacing: 10) {
                ProgressView()
                Text("Syncing \(store.selectedView.title)…")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        } else if store.isLoadingMore {
            VStack(spacing: 10) {
                ProgressView()
                Text("Loading older messages…")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        } else {
            let title = emptyViewTitle
            ContentUnavailableView(
                title.0,
                systemImage: title.1,
                description: Text(title.2)
            )
            // Nothing cached here (a label whose mail is all older than the
            // window): ask Gmail, as at the end of a list (DEC-124).
            .onAppear { if store.hasMoreThreads { store.loadMoreThreads() } }
        }
    }

    private var emptyViewTitle: (String, String, String) {
        switch store.selectedView {
        case .trash:
            return ("Trash is empty", "trash", "Deleted conversations will appear here.")
        case .spam:
            return ("No spam on this Mac", "exclamationmark.octagon",
                    "Spam received since this account was added appears here. Older spam stays on Gmail.")
        case .important:
            return ("No important conversations", "flag",
                    "Conversations Gmail marks as important will appear here.")
        case .sent:
            return ("No sent conversations", "paperplane", "Messages you send will appear here.")
        case .drafts:
            return ("No drafts", "doc", "Unsent messages will appear here.")
        case .starred:
            return ("No starred conversations", "star", "Star a conversation to keep it here.")
        case .snoozed:
            return ("Nothing snoozed", "clock", SnoozeScope.note)
        default:
            return ("Nothing in \(store.selectedView.title)", "tray", "You're all caught up.")
        }
    }

    /// Cached grouping — rebuilt only when inputs change, not every body pass.
    @State private var grouped: [(String, [MailThread])] = []
    @State private var flatDisplayOrder: [String] = []
    /// Per-thread display strings and sorted label chips, cached alongside
    /// `grouped`. Their inputs (thread fields, labelsByAccount) are already
    /// recompute triggers, and building them in the row — HTML-entity
    /// decoding, hex color parsing, date formatting for VoiceOver — redid
    /// that work on every row body pass.
    @State private var rowDisplay: [String: ThreadRowDisplay] = [:]
    /// Bumped by every layout pass. `ThreadListSections` compares this
    /// instead of the (non-Equatable) grouped tuples to decide whether its
    /// body must re-run.
    @State private var layoutGeneration = 0

    private static let prioritySection = "Priority"

    /// Labels view: sections the user folded shut. Keyboard nav skips them.
    @State private var collapsedLabels: Set<String> = []

    private func isCollapsed(_ title: String) -> Bool {
        store.selectedView == .labels && collapsedLabels.contains(title)
    }

    /// Everything `recomputeLayout` (and `groups()`) reads, as one value.
    /// One `onChange` over this replaces a dozen separate ones: a reload that
    /// swaps `threads` and `vipThreadIds` in the same transaction used to
    /// fire two full layout passes. Array/Set/Dictionary `==` short-circuits
    /// on shared storage, so the unchanged comparison stays cheap.
    private struct LayoutInputs: Equatable {
        var threads: [MailThread]
        var vipThreadIds: Set<String>
        var selectedView: MailboxView
        var groupByRaw: String
        var priorityModeRaw: String
        var vipAlwaysPins: Bool
        var priorityWindowDays: Int
        var priorityMaxCount: Int
        var collapsedLabels: Set<String>
        // groups() reads these — without them the cached sections go stale
        // (aiCategory grouping, Labels view after rename/reorder).
        var aiCategories: [String: String]
        var labelsByAccount: [String: [LabelRow]]
        var suppressedDraftThreadIds: Set<String>
        // Hidden-category set feeds Priority hoist suppression — recompute
        // even when threads identity is unchanged (star pin-through).
        var effectiveCategoryHide: Set<String>
        var categoryRowsOff: Set<String>
        // labelSections orders its sections by the accounts list.
        var accounts: [Account]
        // The list's OpenPGP seal, from readings already made.
        var pgpListSeals: [PGPCenter.ListSealKey: String]
    }

    private var layoutInputs: LayoutInputs {
        LayoutInputs(
            threads: store.threads,
            vipThreadIds: store.vipThreadIds,
            selectedView: store.selectedView,
            groupByRaw: groupByRaw,
            priorityModeRaw: priorityModeRaw,
            vipAlwaysPins: vipAlwaysPins,
            priorityWindowDays: priorityWindowDays,
            priorityMaxCount: priorityMaxCount,
            collapsedLabels: collapsedLabels,
            aiCategories: store.aiCategories,
            labelsByAccount: store.labelsByAccount,
            suppressedDraftThreadIds: store.suppressedDraftThreadIds,
            effectiveCategoryHide: store.effectiveCategoryHide,
            categoryRowsOff: store.categoryRowsOff,
            accounts: store.accounts,
            pgpListSeals: store.openPGP.listSeals)
    }

    /// Rebuild Priority + group sections and keyboard `displayOrder`.
    /// When `scrollProxy` is provided, consume a pending star-scroll hold and
    /// restore the viewport so starring into Priority does not jump the list.
    private func recomputeLayout(scrollProxy: ScrollViewProxy? = nil) {
        PerfMetrics.measure(.listGroup, meta: "n=\(store.threads.count)") {
            let visibleThreads = store.selectedView == .drafts
                ? store.threads.filter { !store.suppressedDraftThreadIds.contains($0.id) }
                : store.threads
            var display: [String: ThreadRowDisplay] = [:]
            display.reserveCapacity(visibleThreads.count)
            let seals = store.openPGP.listSeals
            let projected = store.trashViewProjectedIds
            for thread in visibleThreads {
                let rowChips = thread.labels
                    .compactMap { store.labelChip($0, account: thread.accountId) }
                    .sorted { $0.name < $1.name }
                // A projected Trash row opens cards with no badge: no seal.
                display[thread.id] = ThreadRowDisplay(thread: thread, labels: rowChips,
                                                      seals: projected.contains(thread.id) ? [:] : seals)
            }
            rowDisplay = display
            let mode = PrioritySplit.Mode(rawValue: priorityModeRaw) ?? .starred
            let (priority, rest) = PrioritySplit.partition(
                visibleThreads,
                mode: store.selectedView == .inbox ? mode : .off,
                vipThreadIds: store.vipThreadIds,
                vipAlwaysPins: vipAlwaysPins,
                hiddenCategories: store.effectiveCategoryHide,
                categoryRowsOff: store.categoryRowsOff,
                newerThan: PrioritySplit.cutoff(days: priorityWindowDays),
                maxCount: PrioritySplit.cap(priorityMaxCount))
            var out: [(String, [MailThread])] = []
            if !priority.isEmpty { out.append((Self.prioritySection, priority)) }
            out += groups(rest)
            grouped = out
            layoutGeneration &+= 1
            flatDisplayOrder = out.flatMap { isCollapsed($0.0) ? [] : $0.1.map(\.id) }
            // prioritySectionIds drives unstar auto-advance within the section.
            // Both write-backs below are no-ops when nothing changed, so a
            // layout pass can't republish the store and loop back here.
            store.updateDisplayOrder(flatDisplayOrder,
                                     prioritySectionIds: priority.map(\.id))
            // Superhuman-style: land with the top row already selected
            // (highlight only — never opens) so ↩ opens it right away.
            store.autoSelectTopThread()

            // Star-into-Priority: NSTableView scrolls the selected row into
            // view after its position jumps to the Priority section. Counter
            // that one-shot by scrolling the pre-star neighbor back into place
            // with animations disabled (no second animated jump).
            if let proxy = scrollProxy,
               let holdId = store.consumeStarScrollHold() {
                let selectedId = store.selectedThreadId
                let priorityIds = Set(priority.map(\.id))
                if StarNavAnchor.shouldRestoreScrollHold(
                    holdId: holdId,
                    selectedId: selectedId,
                    holdPresentInOrder: flatDisplayOrder.contains(holdId),
                    selectedInPriority: selectedId.map { priorityIds.contains($0) } ?? false
                ) {
                    // After the layout pass so the hold row's identity exists.
                    DispatchQueue.main.async {
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) {
                            proxy.scrollTo(holdId, anchor: nil)
                        }
                    }
                }
            }
        }
    }

    private func groups(_ threads: [MailThread]) -> [(String, [MailThread])] {
        // The Labels view always groups by label (that's the whole point),
        // regardless of the user's grouping preference.
        if store.selectedView == .labels { return labelSections(threads) }
        switch groupBy {
        case .date: return groupedByDate(threads)
        case .starred: return partition(threads, "Starred", "Everything else") { $0.isStarred }
        case .important: return partition(threads, "Important", "Everything else") { $0.labels.contains("IMPORTANT") }
        case .unread: return partition(threads, "Unread", "Read") { $0.isUnread }
        case .sender: return groupedBy(threads) { $0.fromDisplay }
        case .label: return groupedBy(threads) { thread in
            let userLabel = thread.labels
                .compactMap { store.labelName($0, account: thread.accountId) }
                .sorted().first
            return userLabel ?? "No label"
        }
        case .aiCategory: return groupedBy(threads) { store.aiCategories[$0.id] ?? "Unsorted" }
        }
    }

    /// Labels view: one section per user label, in the
    /// organizer's label order; a thread files under its first label in
    /// that order (each thread appears once so keyboard nav stays sane).
    private func labelSections(_ threads: [MailThread]) -> [(String, [MailThread])] {
        var orderedNames: [String] = []
        var seen = Set<String>()
        for account in store.accounts {
            for label in store.userLabels(forAccount: account.id)
            where seen.insert(label.name).inserted {
                orderedNames.append(label.name)
            }
        }
        let rank = Dictionary(orderedNames.enumerated().map { ($1, $0) },
                              uniquingKeysWith: { first, _ in first })
        var buckets: [String: [MailThread]] = [:]
        for thread in threads {
            let name = thread.labels
                .compactMap { store.labelName($0, account: thread.accountId) }
                .min { (rank[$0] ?? .max) < (rank[$1] ?? .max) }
            buckets[name ?? "No label", default: []].append(thread)
        }
        var out = orderedNames.compactMap { name in buckets[name].map { (name, $0) } }
        if let rest = buckets["No label"] { out.append(("No label", rest)) }
        return out
    }

    private func groupedByDate(_ threads: [MailThread]) -> [(String, [MailThread])] {
        // Bucket by the date the list is ordered on and the row shows
        // (`lastDate`): as Gmail, your own reply bumps the conversation.
        ThreadDateSections.group(threads) { $0.lastDate }
    }

    private func partition(_ threads: [MailThread], _ yes: String, _ no: String,
                           test: (MailThread) -> Bool) -> [(String, [MailThread])] {
        let hits = threads.filter(test)
        let misses = threads.filter { !test($0) }
        var out: [(String, [MailThread])] = []
        if !hits.isEmpty { out.append((yes, hits)) }
        if !misses.isEmpty { out.append((no, misses)) }
        return out
    }

    private func groupedBy(_ threads: [MailThread],
                           _ key: (MailThread) -> String) -> [(String, [MailThread])] {
        let buckets = Dictionary(grouping: threads, by: key)
        return buckets
            .sorted { ($0.value.first?.lastDate ?? .distantPast) > ($1.value.first?.lastDate ?? .distantPast) }
            .map { ($0.key, $0.value) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.selectedView == .snoozed && store.committedSearch.isEmpty
                && groupedThreadCount > 0 {
                // Gmail's own snoozes are not in the API: say so where the
                // user looks for them (the empty state says the same).
                Label(SnoozeScope.note, systemImage: "laptopcomputer")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                Divider()
            }
            // While a search is committed, a banner above
            // the filter bar makes it unmistakable that the list is filtered.
            if !store.committedSearch.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Text("Results for")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Text("\u{201C}\(store.committedSearch)\u{201D}")
                        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text("· \(store.threads.count)")
                        .font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    // Pulls matches from Gmail beyond the local cache.
                    Button { store.searchAllGmail() } label: {
                        Text(store.serverSearching ? "Searching…" : "Search all of Gmail")
                            .font(.system(size: 11.5))
                    }
                    .buttonStyle(.borderless)
                    .disabled(store.serverSearching)
                    .accessibilityIdentifier("searchAllGmail")
                    .help("Pull matching messages from Gmail, beyond the local cache")
                    Button {
                        store.clearSearch()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 11))
                            Text("Clear").font(.system(size: 11.5))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Back to \(store.selectedView.title) (Esc)")
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.accentFill.opacity(0.08))
                Divider()
            }
            FilterBar()
            Divider()
            if !store.checkedThreadIds.isEmpty {
                multiSelectBar
                Divider()
            }
            // Drafts of encrypted messages, on this Mac only (DEC-097): not
            // Gmail threads and not in the search index, so not while
            // searching. None with the switch off.
            if showsEncryptedDrafts {
                EncryptedDraftsSection()
                Divider()
            }
            // ScrollViewReader counters the star-into-Priority scroll jump
            // (NSTableView keeps the selected row visible after re-partition).
            ScrollViewReader { proxy in
            ThreadSelectionList(
                topMargin: 40 * fontScale,
                bottomMargin: 12 * fontScale,
                // A selection the list makes on its own (macOS 27 picks the
                // first row when the list takes focus with none) is a
                // highlight, not a click: see `ListSelectionSource`.
                onSelect: { store.selectThread($0, intent: ListSelectionSource.intent(
                    for: NSApp.currentEvent?.type,
                    hadSelection: store.selectedThreadId != nil)) }
            ) {
                ThreadListSections(
                    grouped: grouped,
                    rowDisplay: rowDisplay,
                    layoutGeneration: layoutGeneration,
                    collapsedLabels: collapsedLabels,
                    onToggleCollapsed: { title in
                        withAnimation(PMMotion.feedback) {
                            if collapsedLabels.contains(title) { collapsedLabels.remove(title) }
                            else { collapsedLabels.insert(title) }
                        }
                    }
                )
            }
            .onAppear { recomputeLayout(scrollProxy: proxy) }
            // Every layout input in one comparison — see `LayoutInputs`.
            .onChange(of: layoutInputs) { recomputeLayout(scrollProxy: proxy) }
            // A click on the current folder: back to the first row, as Gmail.
            .background(ListScrollToTop(token: store.listScrollToTopToken))
            // A thread restored after an account switch: bring its row into view.
            .onChange(of: store.scrollToThreadId) {
                guard let id = store.scrollToThreadId else { return }
                store.scrollToThreadId = nil
                DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
            }
            // Date buckets ("Today"/"Yesterday") and the Priority recency
            // cutoff capture "now" at recompute time — refresh at midnight
            // (and on time-zone changes) so they don't go stale overnight.
            // The notification can arrive off-main; @State needs main.
            .onReceive(NotificationCenter.default
                .publisher(for: .NSCalendarDayChanged)
                .receive(on: RunLoop.main)) { _ in
                recomputeLayout(scrollProxy: proxy)
            }
            } // ScrollViewReader
        }
        .background(Color.mailContent)
        .navigationTitle(isSearching ? "Search" : store.selectedView.title)
        // The view glyph next to the title is declared in ContentView
        // (`listColumnWithSearch`), after the sidebar button.
        .overlay {
            if groupedThreadCount == 0 && !showsEncryptedDrafts {
                emptyState
            }
        }
        // Undo toast and notice toast (both bottom-leading) live in ContentView.
        .sheet(item: Binding(get: { store.rowFilterTarget }, set: { store.rowFilterTarget = $0 })) {
            GmailFilterEditorSheet(target: $0)
        }
    }

    private var isSearching: Bool { store.isSearchActive }

    private var showsEncryptedDrafts: Bool {
        store.selectedView == .drafts && store.committedSearch.isEmpty && !store.visibleEncryptedDrafts.isEmpty
    }

    /// Compact bulk-action strip when one or more checkboxes are on.
    private var multiSelectBar: some View { SelectionBar() }
}

/// The view glyph next to the list column's title: the filled form, as on
/// the selected sidebar row, in the same neutral tint. ContentView declares
/// it (`listColumnWithSearch`), after the sidebar button in the same toolbar.
struct ListFolderGlyph: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        // While searching, no folder stays as context (as Gmail web): the
        // search covers all mail except Trash and Spam.
        Image(systemName: store.isSearchActive ? "magnifyingglass" : store.selectedView.selectedIcon)
            .foregroundStyle(.mailIcon(selected: false))
            .accessibilityHidden(true)
    }
}

/// The bulk bar above the list while rows are checked: "N selected", "esc to
/// clear", the actions (`SelectionBarState.actions`, Gmail's order) and the
/// close button. When the column is too narrow the hint goes first, then the
/// trailing actions move under More (⋮), as in Gmail (`SelectionBarLayout.fit`).
/// Every action acts on the checked rows still in the list.
private struct SelectionBar: View {
    @Environment(MailStore.self) private var store
    @AppStorage("fontScale") private var fontScale = 1.0
    @State private var barWidth = 0.0
    @State private var countWidth = 0.0
    @State private var hintWidth = 0.0
    @State private var closeWidth = 0.0

    /// The key bound to the action's command, if any: no shortcut, no hint.
    private func shortcut(for action: SelectionBarAction) -> String? {
        let command: ShortcutCommand
        switch action {
        case .archive: command = .archive
        case .moveToInbox: command = .moveToInbox
        case .reportSpam, .notSpam: command = .markSpam
        case .trash: command = .trash
        case .toggleRead: command = .toggleRead
        case .snooze: command = .snooze
        case .moveTo: command = .moveTo
        case .labelAs: command = .label
        case .star: command = .toggleStar
        }
        return store.keyBindings.key(for: command)
    }

    /// The checked rows still in the list, in list order.
    private var checkedIds: [String] { store.checkedThreadsInOrder.map(\.id) }

    private func perform(_ action: SelectionBarAction) {
        switch action {
        case .archive: store.archiveChecked()
        case .moveToInbox: store.moveToInboxTargets(ids: checkedIds)
        // Both through the `!` key's bulk path: Gmail's Report spam, or Not
        // spam when every row is spam already.
        case .reportSpam, .notSpam: store.markSpamChecked()
        case .trash: store.trashChecked()
        case .toggleRead: store.toggleReadChecked()
        case .snooze: store.mailboxOverlay = .snoozeChecked
        case .moveTo: store.openMovePicker(ids: checkedIds)
        case .labelAs: store.openLabelPicker(ids: checkedIds)
        case .star: store.toggleStarChecked()
        }
    }

    var body: some View {
        let checked = store.checkedThreadsInOrder
        // `actionableCheckedThreads`, without reading the checked set twice.
        let state = SelectionBarState(actionable: checked.filter { !store.isPartlyTrashedRow($0) },
                                      checked: checked)
        let actions = state.actions
        let side = SelectionBarLayout.side(fontScale: fontScale)
        // One slot more: Gmail's More (⋮) is always there, for Forward as
        // attachment; it also takes the buttons that do not fit.
        let fit = SelectionBarLayout.fit(actions: actions.count + 1, barWidth: barWidth,
                                         countWidth: countWidth, hintWidth: hintWidth,
                                         closeWidth: closeWidth, side: side)
        let visible = min(fit.visible, actions.count)
        HStack(spacing: SelectionBarLayout.itemSpacing) {
            Text("\(store.checkedThreadIds.count) selected")
                .font(.system(size: 12 * fontScale, weight: .semibold))
                .monospacedDigit()
                .fixedSize()
                .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { countWidth = $0 }
                // The hint's natural width, measured even while it is left
                // out (a background takes no room), so it comes back once
                // there is room again.
                .background(alignment: .leading) {
                    hint.hidden().accessibilityHidden(true)
                        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { hintWidth = $0 }
                }
                .accessibilityIdentifier("selectionBar.count")
            if fit.showsHint {
                hint.accessibilityIdentifier("selectionBar.hint")
            }
            Spacer(minLength: SelectionBarLayout.minSpacer)
            HStack(spacing: SelectionBarLayout.spacing) {
                ForEach(actions.prefix(visible), id: \.self) { action in
                    button(action, state: state, side: side)
                }
                moreMenu(Array(actions.dropFirst(visible)), state: state, side: side)
            }
            Button {
                store.clearCheckedThreads()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { closeWidth = $0 }
            .help("Clear selection (Esc)")
            .accessibilityLabel("Clear selection")
            .accessibilityIdentifier("selectionBar.close")
        }
        .font(.system(size: 12 * fontScale))
        .padding(.horizontal, SelectionBarLayout.padding).padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { barWidth = $0 }
        .background(.accentFill.opacity(0.08))
    }

    private var hint: some View {
        Text("esc to clear")
            .font(.system(size: 11 * fontScale))
            .foregroundStyle(.secondary)
            .fixedSize()
    }

    @ViewBuilder
    private func button(_ action: SelectionBarAction, state: SelectionBarState, side: Double) -> some View {
        let flag = state.flag(for: action)
        let look = SelectionBarIcon(symbol: action.symbol(flag: flag), side: side, fontScale: fontScale)
        Group {
            if action == .snooze {
                // The row menu's snooze presets, over the checked set.
                Menu {
                    SnoozePresetMenuItems(thread: nil)
                    Button("Pick date & time…") { perform(.snooze) }
                } label: { look }
                // `.button` + plain keeps the custom square label (a
                // borderless menu draws only the glyph).
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            } else {
                Button { perform(action) } label: { look }
                    .buttonStyle(PressScaleButtonStyle())
            }
        }
        .help(action.tooltip(flag: flag, shortcut: shortcut(for: action)))
        .accessibilityLabel(action.title(flag: flag))
        .accessibilityIdentifier("selectionBar.\(action.rawValue)")
        .disabled(!state.isEnabled(action))
    }

    /// Gmail's More (⋮): the actions that did not fit, in the same order,
    /// then Forward as attachment.
    private func moreMenu(_ rest: [SelectionBarAction], state: SelectionBarState, side: Double) -> some View {
        Menu {
            ForEach(rest, id: \.self) { action in
                let flag = state.flag(for: action)
                let label = Label(action.title(flag: flag), systemImage: action.symbol(flag: flag))
                Group {
                    if action == .snooze {
                        Menu {
                            SnoozePresetMenuItems(thread: nil)
                            Button("Pick date & time…") { perform(.snooze) }
                        } label: { label }
                    } else {
                        Button { perform(action) } label: { label }
                    }
                }
                .disabled(!state.isEnabled(action))
                .accessibilityIdentifier("selectionBar.more.\(action.rawValue)")
            }
            if !rest.isEmpty { Divider() }
            Button {
                store.forwardAsAttachment(threads: store.actionableCheckedThreads)
            } label: {
                Label(ThreadRowMenuItem.forwardAsAttachment.title(),
                      systemImage: ThreadRowMenuItem.forwardAsAttachment.symbol)
            }
            .disabled(!(state.canAct && state.hasMail))
            .accessibilityIdentifier("selectionBar.more.forwardAsAttachment")
        } label: {
            SelectionBarIcon(symbol: "ellipsis", side: side, fontScale: fontScale)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More")
        .accessibilityIdentifier("selectionBar.more")
    }
}

/// One icon of the bulk bar: the row hover actions' glyph size in a fixed
/// square target, with a faint hover wash.
private struct SelectionBarIcon: View {
    let symbol: String
    let side: Double
    let fontScale: Double
    @State private var hovering = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: ThreadRowActionLayout.iconSize * fontScale))
            .foregroundStyle(.secondary)
            .frame(width: side, height: side)
            .background(hovering ? Color.primary.opacity(0.08) : .clear,
                        in: RoundedRectangle(cornerRadius: PMRadius.sm))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// The thread `List` plus its selection binding — the only list-level view
/// that observes `ListFocusState`. A ↓ / j re-runs just this body: the List
/// gets the new selection (NSTableView highlight + scroll-into-view), and
/// `content` is a value built by `ThreadListView`, so its Equatable
/// sections skip their body entirely. Per-row focus flows through
/// `FocusedThreadRow`.
///
/// Do NOT wrap `content` in `.equatable()`. The wrapper hides the tagged
/// rows from `List(selection:)`: clicks stop selecting and the highlight
/// never moves (shipped once, reverted in 9074323). SwiftUI already uses
/// `ThreadListSections`' own `==` because the view is not plain data —
/// verified in the demo build: three ↓ presses re-ran this body three
/// times and `ThreadListSections` / `ThreadListView` bodies zero times.
private struct ThreadSelectionList<Content: View>: View {
    @EnvironmentObject private var listFocus: ListFocusState
    @AppStorage("fontScale") private var fontScale = 1.0
    /// The list's width, once measured; nil keeps the single line.
    @State private var listWidth: Double?
    let topMargin: CGFloat
    let bottomMargin: CGFloat
    let onSelect: (String?) -> Void
    let content: Content

    init(topMargin: CGFloat,
         bottomMargin: CGFloat,
         onSelect: @escaping (String?) -> Void,
         @ViewBuilder content: () -> Content) {
        self.topMargin = topMargin
        self.bottomMargin = bottomMargin
        self.onSelect = onSelect
        self.content = content()
    }

    var body: some View {
        // Only a real change selects. macOS 27 also writes back the
        // selection the list already has (the quietly pre-highlighted top
        // row at launch), which read as a click and opened it; a click on the
        // selected row opens it through `requestOpenSelected` instead.
        List(selection: Binding(get: { listFocus.id },
                                set: { if $0 != listFocus.id { onSelect($0) } })) {
            content
        }
        .listStyle(.plain)
        // Section headers take their content's height, not the taller
        // system minimum.
        .environment(\.defaultMinListHeaderHeight, 1)
        .scrollContentBackground(.hidden)
        // Matching air above the first group.
        .contentMargins(.top, topMargin, for: .scrollContent)
        // Sections have no footer: keep the last row off the window edge.
        .contentMargins(.bottom, bottomMargin, for: .scrollContent)
        // Gmail's narrow rows: three lines below the threshold. Rows read it
        // from the environment, so only a crossing redraws them.
        .environment(\.threadRowWraps, listWidth.map {
            ThreadRowWrapping.wraps(width: $0, fontScale: fontScale)
        } ?? false)
        .onGeometryChange(for: Double.self) { Double($0.size.width.rounded()) } action: { listWidth = $0 }
    }
}

private struct ThreadRowWrapsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Thread rows wrap onto three lines (`ThreadRowWrapping`).
    var threadRowWraps: Bool {
        get { self[ThreadRowWrapsKey.self] }
        set { self[ThreadRowWrapsKey.self] = newValue }
    }
}

/// Section headers, rows, and the load-older footer. Equatable (by
/// conformance only — see `ThreadSelectionList`) on the
/// layout generation (plus the collapsed set its headers draw), so a focus
/// move — which re-runs `ThreadSelectionList` — never rebuilds row models,
/// swipe actions, or context menus. Store properties read here (checks, AI
/// categories, paging flags, VIPs for the menu) are tracked by Observation
/// on this view directly, so they still invalidate it without going
/// through `==`.
private struct ThreadListSections: View, Equatable {
    @Environment(MailStore.self) private var store
    @AppStorage("fontScale") private var fontScale = 1.0
    let grouped: [(String, [MailThread])]
    let rowDisplay: [String: ThreadRowDisplay]
    let layoutGeneration: Int
    let collapsedLabels: Set<String>
    let onToggleCollapsed: (String) -> Void

    private static let prioritySection = "Priority"
    /// Air between a section's last row and the next header's title,
    /// times the font scale.
    private static let sectionGap: CGFloat = 6
    /// What the plain List adds above a header's content (macOS 26).
    private static let systemHeaderTopInset: CGFloat = 4

    // `grouped` and `rowDisplay` only change inside a layout pass, which
    // bumps `layoutGeneration`. The closure mutates the parent's @State
    // (reference-backed), so a kept old copy stays correct.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.layoutGeneration == rhs.layoutGeneration
            && lhs.collapsedLabels == rhs.collapsedLabels
    }

    private func isCollapsed(_ title: String) -> Bool {
        store.selectedView == .labels && collapsedLabels.contains(title)
    }

    var body: some View {
        let multiSelectActive = !store.checkedThreadIds.isEmpty
        // The row menus' checked set, built once per body pass, not per row.
        let checkedForMenu = store.checkedThreadIds.count > 1 ? store.checkedThreadsInOrder : []
        ForEach(grouped, id: \.0) { title, threads in
            Section {
                if !isCollapsed(title) {
                ForEach(threads) { thread in
                    let checked = store.checkedThreadIds.contains(thread.id)
                    FocusedThreadRow(
                        model: ThreadRowModel(
                            thread: thread,
                            isFocused: false,
                            isChecked: checked,
                            multiSelectActive: multiSelectActive,
                            category: store.aiCategories[thread.id],
                            display: rowDisplay[thread.id]
                                ?? ThreadRowDisplay(thread: thread, labels: [])),
                        onToggleCheck: { shift in
                            store.toggleChecked(thread.id, extendRange: shift)
                        },
                        onOpenIfFocused: { store.requestOpenSelected() },
                        onStar: { store.toggleStar(thread) },
                        onToggleImportant: { store.setImportantTargets(!thread.isImportant, thread: thread) },
                        onArchive: {
                            // Gmail: Archive for Inbox mail, Move to Inbox otherwise.
                            if InboxMove.offered(for: thread) {
                                store.moveToInboxTargets(thread)
                            } else {
                                store.archive(thread)
                            }
                        },
                        onSnooze: { store.mailboxOverlay = .snoozeThread(thread) },
                        onTrash: { store.trash(thread) },
                        onToggleRead: { store.setRead(thread, read: thread.isUnread) }
                    )
                        .tag(thread.id)
                        .id(thread.id)
                        .accessibilityIdentifier("threadRow.\(thread.id)")
                        // Read-row wash, checked wash, and with a custom accent the focused row's highlight
                        // is drawn here (`AccentSelectionBackground`).
                        .listRowBackground(
                            ThreadRowBackground(
                                focus: store.listFocus, threadId: thread.id,
                                checked: checked, unread: thread.isUnread))
                        .swipeActions(edge: .trailing) {
                            if InboxMove.offered(for: thread) {
                                Button { store.moveToInboxTargets(thread) } label: {
                                    Label(InboxMove.title, systemImage: InboxMove.symbol)
                                }.tint(.green)
                            } else {
                                Button { store.archive(thread) } label: {
                                    Label("Archive", systemImage: "archivebox")
                                }.tint(.green)
                            }
                            Button(role: .destructive) { store.trash(thread) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .contextMenu { threadMenu(thread, checked: checkedForMenu) }
                }
                }
            } header: {
                // Compact so the pinned (sticky) header stays a thin
                // line while scrolling. Primary label colour: at least as dark
                // as the sender and subject of any row, in both appearances.
                // The whole break between sections is this header: a small
                // gap, then the title at its own height. No footer: on macOS
                // a footer is a row of its own (minimum height, no row
                // background), which read as a missing white row.
                Group {
                    if store.selectedView == .labels {
                        labelSectionHeader(title, count: threads.count)
                    } else {
                        HStack(spacing: 4) {
                            if title == Self.prioritySection {
                                // Inherits the header's primary colour: the
                                // word "Priority" says what the section is.
                                Image(systemName: "star.fill")
                                    .font(.system(size: 9 * fontScale))
                                    .accessibilityHidden(true)
                            }
                            Text(title)
                        }
                        .font(.system(size: 12 * fontScale, weight: .semibold))
                        .foregroundStyle(.primary)
                    }
                }
                .accessibilityIdentifier("threadSectionHeader.\(title)")
                // The List pads header content above and below (4 pt each
                // on macOS 26) and ignores `listRowInsets` on headers. Take
                // back the top one only: a system with a different inset can
                // then only widen the gap, never clip the title or the pill.
                .padding(.top, Self.sectionGap * fontScale - Self.systemHeaderTopInset)
            }
        }
        if store.olderMailOffline {
            // DEC-124: no network for older mail. No automatic retry; the
            // footer comes back once a sync succeeds.
            Section {
                Text("Offline")
                    .font(.system(size: 12 * fontScale))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .accessibilityIdentifier("threadListOlderFooter.offline")
            }
        } else if store.hasMoreThreads || store.isLoadingMore {
            Section {
                Button {
                    store.loadMoreThreads()
                } label: {
                    HStack {
                        Spacer()
                        if store.isLoadingMore {
                            ProgressView().controlSize(.small)
                            Text("Loading older messages…")
                                .font(.system(size: 12 * fontScale))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Load older conversations")
                                .font(.system(size: 12 * fontScale))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .disabled(store.isLoadingMore)
                .accessibilityIdentifier("threadListOlderFooter")
                // Near-end auto-load so deep scroll feels continuous: the
                // cache first, then Gmail (DEC-124).
                .onAppear { store.loadMoreThreads() }
            }
        }
    }

    /// Labels view header: the label name as its colored pill,
    /// plus a count and a collapse chevron; clicking folds the section.
    private func labelSectionHeader(_ title: String, count: Int) -> some View {
        let colors = title == "No label" ? LabelColors.none : store.labelColors(anyAccount: title)
        let folded = collapsedLabels.contains(title)
        return Button {
            onToggleCollapsed(title)
        } label: {
            HStack(spacing: 6) {
                LabelPill(name: title, colors: colors, fontSize: 12 * fontScale)
                Text("\(count)")
                    .font(.system(size: 11 * fontScale).monospacedDigit())
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9 * fontScale, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(folded ? 0 : 90))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func threadMenu(_ thread: MailThread, checked: [MailThread]) -> some View {
        // One row, or the checked set it belongs to (`ThreadRowMenu.targets`):
        // the view and the menu state read the same answer.
        let targets = ThreadRowMenu.targets(row: thread, checked: checked)
        let bulk = targets.count > 1
        // `inDrafts` (live DRAFT only) — not labels.contains("DRAFT"), which
        // is the historical union and stays true after discarded DRAFT+TRASH
        // (Fund Expense / Anna). Edit/Delete would no-op on those threads.
        // Single-row items: not over a checked set.
        if thread.inDrafts && !bulk {
            Button { store.editDraft(inThread: thread) } label: {
                Label("Edit Draft", systemImage: "square.and.pencil")
                    .labelStyle(.titleAndIcon)
            }
            Button(role: .destructive) {
                if let draft = store.newestDraft(inThread: thread.id) {
                    store.confirmingDraftDelete = draft
                }
            } label: {
                Label("Delete Draft", systemImage: "trash")
                    .labelStyle(.titleAndIcon)
            }
            Divider()
        }
        // Gmail web's right-click menu, in its groups and order
        // (`ThreadRowMenu`), then the app's own items. On one of several
        // checked rows it acts on the checked set, as Gmail does.
        // `fromEmail` is the denormalized newest-sender address; the menu
        // builder runs for every visible row on each body pass, so it must
        // not query the database per row (the checked set is read only for
        // a checked row of a multi-selection).
        let address = SenderSearch.strictAddress(thread.fromEmail)
        let vipAction = thread.fromEmail.contains("@")
            ? ParticipantMenuVIP.action(email: thread.fromEmail, vipEmails: store.vipEmails,
                                        ownEmails: store.ownEmailAddresses)
            : nil
        let state = ThreadRowMenu.State(
            threads: targets,
            // A Trash row of an otherwise live conversation takes no
            // thread-wide action (`MailStore.isPartlyTrashedRow`).
            isPartlyTrashed: { store.isPartlyTrashedRow($0) },
            senderAddress: address,
            senderIsVIP: vipAction.map { action -> Bool in
                if case .remove = action { return true }
                return false
            })
        let groups = ThreadRowMenu.groups(state)
        // Once per menu, not per item.
        let sender = SenderSearch.displayName(thread.fromDisplay, address: address ?? "")
        let ids = bulk ? targets.map(\.id) : []
        ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            ForEach(group, id: \.self) { item in
                threadMenuItem(item, thread: thread, bulkIds: ids, sender: sender,
                               address: address, vipAction: vipAction)
                    .disabled(ThreadRowMenu.isDisabled(item, state))
                    .accessibilityIdentifier("rowMenu.\(item.rawValue)")
            }
        }
    }

    /// One item of the row menu. `bulkIds`: the checked set the menu was
    /// built for (empty: this row); Mute, Move to inbox, Move to and Label as
    /// act on exactly those ids, the others through the keys' own bulk paths.
    @ViewBuilder
    private func threadMenuItem(_ item: ThreadRowMenuItem, thread: MailThread, bulkIds: [String],
                                sender: String, address: String?,
                                vipAction: ParticipantMenuVIP.Action?) -> some View {
        let bulk = !bulkIds.isEmpty
        // macOS draws a Label in a menu title-only unless asked for both.
        let label = Label(item.title(sender: sender), systemImage: item.symbol)
            .labelStyle(.titleAndIcon)
        switch item {
        case .reply, .replyAll, .forward:
            // As the keys: the newest *sent* message, never a draft.
            Button {
                guard let msg = store.newestSentMessage(inThread: thread.id) else { return }
                store.openCompose(.init(replyTo: msg, replyAll: item == .replyAll,
                                        forward: item == .forward))
            } label: { label }
        case .forwardAsAttachment:
            Button {
                // Trash copies of live conversations left out (DEC-081).
                let targets = bulk ? ThreadRowMenu.liveTargets(ids: bulkIds, in: store.threads) : [thread]
                store.forwardAsAttachment(threads: targets.filter { !store.isPartlyTrashedRow($0) })
            } label: { label }
        case .moveToInbox:
            Button {
                if bulk { store.moveToInboxTargets(ids: bulkIds) } else { store.moveToInboxTargets(thread) }
            } label: { label }
        case .archive:
            Button { if bulk { store.archiveChecked() } else { store.archive(thread) } } label: { label }
        case .delete:
            Button(role: .destructive) {
                if bulk { store.trashChecked() } else { store.trash(thread) }
            } label: { label }
        case .markUnread, .markRead:
            Button {
                if bulk { store.toggleReadChecked() } else { store.setRead(thread, read: thread.isUnread) }
            } label: { label }
        case .snooze:
            Menu {
                // Its own view so the presets (daypart math + one date format
                // per preset) are computed when the submenu is materialized,
                // not for every row whenever the section body runs.
                SnoozePresetMenuItems(thread: bulk ? nil : thread)
                Button("Pick date & time…") {
                    store.mailboxOverlay = bulk ? .snoozeChecked : .snoozeThread(thread)
                }
                if !bulk, thread.snoozeUntil != nil {
                    Button("Unsnooze") { store.snooze(thread, until: nil) }
                }
                Divider()
                Text(SnoozeScope.short)
            } label: { label }
        case .moveTo:
            Button {
                if bulk { store.openMovePicker(ids: bulkIds) } else { store.openMovePicker(thread: thread) }
            } label: { label }
        case .labelAs:
            Button {
                if bulk { store.openLabelPicker(ids: bulkIds) } else { store.openLabelPicker(for: thread) }
            } label: { label }
        case .mute, .unmute:
            Button {
                if bulk { store.toggleMuteTargets(ids: bulkIds) } else { store.toggleMuteTargets(thread) }
            } label: { label }
        case .findFromSender:
            if let address {
                Button { store.commitSearch(SenderSearch.query(address)) } label: { label }
            }
        case .filterLikeThis:
            // As the header's menu, over the newest message that is not a draft.
            Button {
                guard let msg = store.newestSentMessage(inThread: thread.id) else { return }
                var draft = GmailFilterDraft()
                draft.from = MessageActions.filterFromAddress(msg.fromHeader)
                store.rowFilterTarget = GmailFilterEditTarget(
                    accountId: msg.accountId, original: nil, prefill: draft)
            } label: { label }
        case .star, .unstar:
            Button {
                if bulk { store.toggleStarChecked() } else { store.toggleStar(thread) }
            } label: { label }
        case .remindMe:
            Menu {
                Button("Tomorrow") { store.setReminder(thread, after: 1) }
                Button("In 3 days") { store.setReminder(thread, after: 3) }
                Button("In a week") { store.setReminder(thread, after: 7) }
                if thread.reminderAt != nil {
                    Button("Clear reminder") { store.setReminder(thread, after: nil) }
                }
            } label: { label }
        case .addVIP, .removeVIP:
            if let vipAction {
                Button {
                    switch vipAction {
                    case .add(let e): store.addVIP(e)
                    case .remove(let e): store.removeVIP(e)
                    }
                } label: {
                    Label(ParticipantMenuVIP.title(for: vipAction), systemImage: item.symbol)
                        .labelStyle(.titleAndIcon)
                }
            }
        case .copyLink:
            Button { store.copyThreadLink(thread) } label: { label }
        }
    }
}

/// Snooze presets for one row's context menu. A separate view so
/// `SnoozePresets.presets()` runs once when the menu is built for display —
/// with "now" at open time, so the anchors are never stale — instead of per
/// row on every list body pass.
private struct SnoozePresetMenuItems: View {
    @Environment(MailStore.self) private var store
    /// nil: the checked set (`snoozeChecked`).
    let thread: MailThread?

    var body: some View {
        // Same daypart-aware list as the snooze sheet (includes "This
        // morning" after midnight; drops anchors already past).
        // Key on date: titles can merge on collisions ("Tomorrow morning ·
        // This weekend") and dates are unique after SnoozePresets.dedup.
        ForEach(SnoozePresets.presets(), id: \.date) { preset in
            Button("\(preset.title) (\(SnoozeDateParser.format(preset.date)))") {
                if let thread { store.snooze(thread, until: preset.date) }
                else { store.snoozeChecked(until: preset.date) }
            }
        }
    }
}

/// Per-row focus isolation. Every realized row observes `ListFocusState`,
/// but this body is only a struct copy and a comparison; the `ThreadRow`
/// under it is `.equatable()`, so a focus move re-renders exactly the two
/// rows whose `isFocused` flipped.
private struct FocusedThreadRow: View {
    @EnvironmentObject private var listFocus: ListFocusState
    let model: ThreadRowModel
    let onToggleCheck: (Bool) -> Void
    let onOpenIfFocused: () -> Void
    let onStar: () -> Void
    let onToggleImportant: () -> Void
    let onArchive: () -> Void
    let onSnooze: () -> Void
    let onTrash: () -> Void
    let onToggleRead: () -> Void

    var body: some View {
        var focused = model
        focused.isFocused = listFocus.id == model.thread.id
        return ThreadRow(
            model: focused,
            onToggleCheck: onToggleCheck,
            onOpenIfFocused: onOpenIfFocused,
            onStar: onStar,
            onToggleImportant: onToggleImportant,
            onArchive: onArchive,
            onSnooze: onSnooze,
            onTrash: onTrash,
            onToggleRead: onToggleRead
        )
        .equatable()
    }
}

/// Filter chips above the list, with click-to-refresh.
struct FilterBar: View {
    @Environment(MailStore.self) var store
    /// `@Environment` has no projected value, so controls that need two-way
    /// access to the store go through this instead of `$store`.
    private var bound: Bindable<MailStore> { Bindable(store) }
    @State private var showCategoriesPopover = false
    @State private var showLabelsPopover = false
    @State private var labelQuery = ""
    @State private var filterQuery = ""
    @State private var datePopoverTitle: String?
    @State private var editingField: FilterField?
    @State private var fieldDraft = ""
    @State private var fieldExclude = false
    @State private var showMore = false
    /// Each chip's own width (by `FilterBarItem.id`, "more" for "…") and the
    /// row's: measured off-screen, so they do not depend on what is shown.
    @State private var chipWidths: [String: CGFloat] = [:]
    @State private var chipRowWidth: CGFloat = 0
    @AppStorage("groupBy") private var groupByRaw = GroupBy.date.rawValue
    @AppStorage("showCategoryChip") private var showCategoryChip = true
    @AppStorage("showFilterChip") private var showFilterChip = true

    private var defaultChips: FilterChips { FilterChips.defaults(for: store.selectedView) }

    enum FilterField {
        case from, to, cc, bcc, subject, label

        var title: String {
            switch self {
            case .from: return "From"
            case .to: return "To"
            case .cc: return "Cc"
            case .bcc: return "Bcc"
            case .subject: return "Subject"
            case .label: return "Label"
            }
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            // As the compose toolbar: the chips that do not fit go behind "…",
            // Categories and the active filters last. One layout, its count
            // from widths measured apart from it (no ViewThatFits swap of
            // menus and popovers inside layout).
            chipCluster(shown: shownChipCount)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chipRowWidth = $0 }
                .background(alignment: .leading) { chipMeasurements }
                .clipped()

            // View options: grouping + which chips to show.
            Menu {
                // Reads the resolved choice, so a stored AI-category
                // grouping in a build without AI still selects Date.
                Picker("Group by", selection: Binding(
                    get: { GroupBy.resolved(groupByRaw).rawValue },
                    set: { groupByRaw = $0 })) {
                    ForEach(GroupBy.offered, id: \.rawValue) { g in
                        Label(g.title, systemImage: g.icon).tag(g.rawValue)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Toggle("Show Categories filter", isOn: $showCategoryChip)
                Toggle("Show + Filter", isOn: $showFilterChip)
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Group and display options")

            // Click to update.
            Button {
                Task { await store.syncAll() }
            } label: {
                HStack(spacing: 4) {
                    if store.demoMode {
                        Image(systemName: "sparkles.rectangle.stack")
                        Text("Demo inbox")
                    } else if store.isOffline && store.syncStatus.isEmpty {
                        // Cached mail stays browsable; queued work is counted
                        // here instead of repeated in an error banner.
                        Image(systemName: "wifi.slash")
                        Text(OfflinePolicy.offlineStatusLabel(
                            queuedSends: store.scheduledSends.filter {
                                OfflinePolicy.isWaitingForConnection(sendAt: $0.sendAt)
                            }.count,
                            localDrafts: store.localDrafts.count,
                            pendingEdits: store.pendingThreadOpCount))
                            .accessibilityIdentifier("syncStatusOffline")
                    } else if store.syncStatus.isEmpty {
                        // Redrawn on a clock: a relative time drawn once
                        // read "now" for hours while no pass ended.
                        TimelineView(.periodic(from: .now, by: SyncHealth.refreshInterval)) { context in
                            HStack(spacing: 4) {
                                Image(systemName: lastSyncFailed
                                      ? "exclamationmark.triangle" : "arrow.clockwise")
                                if let text = SyncHealth.toolbarText(
                                    lastSuccess: lastSyncFailed ? lastSyncOfFailing : lastSync,
                                    failed: lastSyncFailed,
                                    undownloaded: store.syncHealth.undownloadedCount(
                                        accounts: store.accounts.map(\.id)),
                                    now: context.date) {
                                    Text(text)
                                        .accessibilityIdentifier("syncStatusLastSync")
                                }
                            }
                        }
                    } else {
                        ProgressView().controlSize(.mini)
                        Text(store.syncStatus)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .appShortcut(.syncAll)
            .help(store.demoMode ? "Fictional mail — syncing is disabled"
                  : store.isOffline ? "Offline — showing cached mail. Queued edits, drafts and sends go out when you're back online. Click to retry."
                  : lastSyncFailed ? "The last sync did not complete. Click to try again (\(AppShortcut.syncAll.glyphs))."
                  : "Sync now (\(AppShortcut.syncAll.glyphs))")
            .disabled(store.demoMode)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    /// The filters that are on besides the quick chips, each removable.
    private var activeFilters: [(title: String, remove: () -> Void)] {
        let c = store.chips
        var out: [(String, () -> Void)] = []
        if c.readOnly { out.append(("Read", { store.chips.read = .any })) }
        if c.showSent { out.append(("Sent", { store.chips.showSent = false })) }
        if c.hasAttachmentOnly { out.append(("Attachment", { store.chips.attachments = .any })) }
        if c.noAttachmentOnly { out.append(("No attachment", { store.chips.attachments = .any })) }
        if c.calendarOnly { out.append(("Calendar events", { store.chips.calendar = .any })) }
        if c.hideCalendar { out.append(("No calendar events", { store.chips.calendar = .any })) }
        if let window = c.dateWindow { out.append(("Date: \(window.title)", { store.chips.dateWindow = nil })) }
        if !c.senderContains.isEmpty {
            out.append(("From\(c.senderExclude ? " ≠" : ":") \(c.senderContains)", { store.chips.senderContains = "" }))
        }
        if !c.toContains.isEmpty { out.append(("To: \(c.toContains)", { store.chips.toContains = "" })) }
        if !c.ccContains.isEmpty { out.append(("Cc: \(c.ccContains)", { store.chips.ccContains = "" })) }
        if !c.bccContains.isEmpty { out.append(("Bcc: \(c.bccContains)", { store.chips.bccContains = "" })) }
        if !c.subjectContains.isEmpty { out.append(("Subject: \(c.subjectContains)", { store.chips.subjectContains = "" })) }
        return out
    }

    /// The row's items in the order they stay on screen (see `FilterChipOverflow`).
    private var barItems: [FilterBarItem] {
        (showCategoryChip ? [FilterBarItem(id: "categories", slot: 0)] : [])
            + activeFilters.indices.map { FilterBarItem(id: "active.\($0)", slot: 10 + $0) }
            + [FilterBarItem(id: "labels", slot: 1), FilterBarItem(id: "unread", slot: 2),
               FilterBarItem(id: "archived", slot: 3), FilterBarItem(id: "filter", slot: 100)]
    }

    /// How many chips the row shows: all until they are measured.
    private var shownChipCount: Int {
        let items = barItems
        let widths = items.compactMap { chipWidths[$0.id] }
        guard widths.count == items.count, let more = chipWidths["more"], chipRowWidth > 0 else {
            return items.count
        }
        return FilterChipOverflow.shownCount(widths: widths, available: chipRowWidth,
                                             spacing: 8, moreWidth: more)
    }

    /// Every chip's label and the "…" label, hidden: their widths feed
    /// `shownChipCount`. Labels only, so no menu or popover is built twice.
    private var chipMeasurements: some View {
        HStack(spacing: 8) {
            ForEach(barItems) { item in
                chipLabelView(item.id).fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chipWidths[item.id] = $0 }
            }
            moreMenu { Button("") {} }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chipWidths["more"] = $0 }
        }
        .fixedSize()
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The one label of each chip: `chipView`, its buttons and the
    /// measurements all use it, so they cannot drift apart.
    @ViewBuilder
    private func chipLabelView(_ id: String) -> some View {
        switch id {
        case "categories":
            chipLabel("Categories: \(store.chips.category.title)",
                      icon: "bookmark.fill", active: store.chips.category.isActive)
        case "labels":
            if let name = store.chips.labelName {
                ActiveLabelChipLabel(name: "\(store.chips.labelExclude ? "≠ " : "")\(name)",
                                     colors: store.labelColors(anyAccount: name))
            } else {
                chipLabel("Labels", icon: "tag", active: false)
            }
        case "unread": chipLabel("Is unread", icon: "envelope.badge", active: store.chips.unreadOnly)
        case "archived": chipLabel("Show archived", icon: "archivebox", active: store.chips.showArchived)
        case "filter":
            if showFilterChip { chipLabel("Filter", icon: "plus", active: false) } else { Color.clear.frame(width: 1, height: 1) }
        default:
            if let i = Int(id.dropFirst("active.".count)), activeFilters.indices.contains(i) {
                activeChip(activeFilters[i].title) {}
            }
        }
    }

    /// The "…" menu: measured with a placeholder entry, shown with the hidden chips.
    private func moreMenu<Entries: View>(@ViewBuilder entries: () -> Entries) -> some View {
        Menu(content: entries) {
            Image(systemName: "ellipsis")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .contentShape(Capsule())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }

    private func chipCluster(shown: Int) -> some View {
        let split = FilterChipOverflow.split(barItems, shown: shown)
        let hidden = Set(split.hidden.map(\.id))
        return HStack(spacing: 8) {
            ForEach(split.visible) { item in chipView(item.id) }
            if !hidden.isEmpty {
                moreMenu { ForEach(split.hidden) { item in menuEntry(item.id) } }
                .help("More filters")
                .accessibilityLabel("More filters")
                .accessibilityIdentifier("filterBar.more")
                // The popovers of a chip behind "…" open from "…".
                .popover(isPresented: hidden.contains("categories") ? $showCategoriesPopover : .constant(false),
                         arrowEdge: .bottom) { CategoriesPopover() }
                .popover(isPresented: hidden.contains("labels") ? $showLabelsPopover : .constant(false),
                         arrowEdge: .bottom) { labelsPopover }
                .popover(isPresented: hidden.contains("filter") ? bound.showFilterMenu : .constant(false),
                         arrowEdge: .bottom) { filterPopover }
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private func chipView(_ id: String) -> some View {
        switch id {
        case "categories":
            Button {
                showCategoriesPopover = true
            } label: {
                chipLabelView("categories")
            }
            .buttonStyle(.plain)
            // Lead-edge anchor: chip title grows right when toggles change
            // ("Not Forums, …" → "…, Updates"); center-anchor would slide the
            // open popover under the cursor.
            .popover(isPresented: $showCategoriesPopover,
                     attachmentAnchor: .point(.bottomLeading), arrowEdge: .bottom) {
                CategoriesPopover()
            }
        case "labels": labelsChip
        case "unread":
            quickChip("unread") {
                store.chips.read = store.chips.unreadOnly ? .any : .unread
            }
        case "archived":
            quickChip("archived") {
                store.chips.showArchived.toggle()
            }
        case "filter": filterButton
        default:
            if let i = Int(id.dropFirst("active.".count)), activeFilters.indices.contains(i) {
                activeChip(activeFilters[i].title, remove: activeFilters[i].remove)
            }
        }
    }

    /// The "…" entry of a chip: it does what the chip does.
    @ViewBuilder
    private func menuEntry(_ id: String) -> some View {
        switch id {
        case "categories":
            Button("Categories: \(store.chips.category.title)") { showCategoriesPopover = true }
        case "labels":
            Button(store.chips.labelName.map { "Label: \($0)" } ?? "Labels") {
                labelQuery = ""
                showLabelsPopover = true
            }
        case "unread":
            Toggle("Is unread", isOn: Binding(
                get: { store.chips.unreadOnly },
                set: { store.chips.read = $0 ? .unread : .any }))
        case "archived":
            Toggle("Show archived", isOn: bound.chips.showArchived)
        case "filter":
            if showFilterChip { Button("Filter") { store.showFilterMenu = true } }
        default:
            if let i = Int(id.dropFirst("active.".count)), activeFilters.indices.contains(i) {
                Button("Remove \(activeFilters[i].title)") { activeFilters[i].remove() }
            }
        }
    }

    /// The "+ Filter" chip. Rendered as an invisible anchor when hidden so
    /// Ctrl-F can still open the popover.
    @ViewBuilder
    private var filterButton: some View {
        Group {
            if showFilterChip {
                Button {
                    store.showFilterMenu = true
                } label: {
                    chipLabelView("filter")
                }
                .buttonStyle(.plain)
                .help("Filter (Ctrl-F)")
            } else {
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .popover(isPresented: bound.showFilterMenu, arrowEdge: .bottom) {
            filterPopover
        }
        .onChange(of: store.showFilterMenu) {
            if store.showFilterMenu { editingField = nil; showMore = false; filterQuery = "" }
        }
    }

    /// Filter menu: primary filters, "More filters"
    /// expansion, and per-field editors.
    @ViewBuilder
    private var filterPopover: some View {
        Group {
            if let field = editingField {
                fieldEditor(field)
            } else {
                filterMenu
            }
        }
        .padding(10)
        .frame(width: 260)
    }

    /// One entry in the "+ Filter" menu. Data-driven so the menu can be
    /// searched (type to narrow across the whole set, primary + "More").
    struct FilterOption: Identifiable {
        enum Kind {
            case field(FilterField)
            case date(String)
            case categories
            case mutate((inout FilterChips) -> Void)
            case showCategory(String)
            case hideCategory(String)
        }
        let icon: String
        let title: String
        let primary: Bool
        let kind: Kind
        var id: String { title }
    }

    /// The full ordered filter list. `primary` ones show before "More filters".
    private var filterOptions: [FilterOption] {
        allFilterOptions.filter { option in
            // Promotions and Social are not offered while closed (`CategoryRows`).
            switch option.kind {
            case .showCategory(let cat), .hideCategory(let cat):
                return !CategoryRows.offered([cat], shown: store.categoryRowsShown).isEmpty
            default: return true
            }
        }
    }

    private var allFilterOptions: [FilterOption] {
        [
            .init(icon: "person.crop.circle", title: "From", primary: true, kind: .field(.from)),
            .init(icon: "paperclip", title: "Has attachments", primary: true,
                  kind: .mutate { $0.attachments = .present }),
            .init(icon: "calendar", title: "Date", primary: true, kind: .date("Date")),
            .init(icon: "calendar.badge.clock", title: "Only show calendar events", primary: true,
                  kind: .mutate { $0.calendar = .present }),
            .init(icon: "person.2", title: "Show \"social\" emails", primary: true,
                  kind: .showCategory("CATEGORY_SOCIAL")),
            .init(icon: "megaphone", title: "Show \"promotional\" emails", primary: true,
                  kind: .showCategory("CATEGORY_PROMOTIONS")),
            .init(icon: "tag", title: "Labels", primary: false, kind: .field(.label)),
            .init(icon: "bookmark", title: "Categories", primary: false, kind: .categories),
            .init(icon: "at", title: "To", primary: false, kind: .field(.to)),
            .init(icon: "at.badge.plus", title: "Cc", primary: false, kind: .field(.cc)),
            .init(icon: "eye.slash", title: "Bcc", primary: false, kind: .field(.bcc)),
            .init(icon: "textformat", title: "Subject", primary: false, kind: .field(.subject)),
            .init(icon: "clock.arrow.circlepath", title: "Received date", primary: false,
                  kind: .date("Received date")),
            .init(icon: "paperplane", title: "Show sent", primary: false,
                  kind: .mutate { $0.showSent = true }),
            .init(icon: "archivebox", title: "Show archived", primary: false,
                  kind: .mutate { $0.showArchived = true }),
            .init(icon: "envelope.open", title: "Is read", primary: false,
                  kind: .mutate { $0.read = .read }),
            .init(icon: "envelope.badge", title: "Is unread", primary: false,
                  kind: .mutate { $0.read = .unread }),
            .init(icon: "paperclip.badge.ellipsis", title: "No attachments", primary: false,
                  kind: .mutate { $0.attachments = .absent }),
            .init(icon: "calendar.badge.minus", title: "Hide calendar events", primary: false,
                  kind: .mutate { $0.calendar = .absent }),
            .init(icon: "bubble.left.and.bubble.right", title: "Show \"forums\" emails", primary: false,
                  kind: .showCategory("CATEGORY_FORUMS")),
            .init(icon: "bubble.left.and.bubble.right", title: "Hide \"forums\" emails", primary: false,
                  kind: .hideCategory("CATEGORY_FORUMS")),
            .init(icon: "info.circle", title: "Show \"updates\" emails", primary: false,
                  kind: .showCategory("CATEGORY_UPDATES")),
            .init(icon: "info.circle", title: "Hide \"updates\" emails", primary: false,
                  kind: .hideCategory("CATEGORY_UPDATES")),
        ]
    }

    private var filterMenu: some View {
        VStack(alignment: .leading, spacing: 1) {
            SearchField(prompt: "Search filters", text: $filterQuery, compact: true) {
                // Enter applies the first match (skipping the date rows, whose
                // action is their own sub-popover).
                let q = filterQuery.trimmingCharacters(in: .whitespaces).lowercased()
                guard !q.isEmpty,
                      let first = filterOptions.first(where: {
                          $0.title.lowercased().contains(q) && !isDateOption($0)
                      })
                else { return }
                activate(first)
            }
            .padding(.bottom, 4)

            let q = filterQuery.trimmingCharacters(in: .whitespaces).lowercased()
            if q.isEmpty {
                // Default layout: primary filters, then the "More filters" set.
                ForEach(filterOptions.filter(\.primary)) { optionRow($0) }
                if !showMore {
                    FilterMenuRow(icon: "ellipsis", title: "More filters") { showMore = true }
                } else {
                    Divider().padding(.vertical, 4)
                    ForEach(filterOptions.filter { !$0.primary }) { optionRow($0) }
                }
            } else {
                // Search across everything at once.
                let matches = filterOptions.filter { $0.title.lowercased().contains(q) }
                if matches.isEmpty {
                    Text("No filters match “\(filterQuery)”")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .padding(.vertical, 6).padding(.horizontal, 6)
                } else {
                    ForEach(matches) { optionRow($0) }
                }
            }

            if store.chips != defaultChips {
                Divider().padding(.vertical, 4)
                HStack {
                    Button("Clear all") { store.chips = defaultChips }
                    Spacer()
                    if savedViewBase != nil {
                        Button("Save as view…") { saveAsView() }
                    }
                }
                .font(.system(size: 12))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
            }
        }
    }

    /// Renders one filter option. Date options keep their sub-popover; the rest
    /// are plain action rows.
    @ViewBuilder
    private func optionRow(_ option: FilterOption) -> some View {
        switch option.kind {
        case .date(let title):
            dateRow(icon: option.icon, title: title)
        default:
            FilterMenuRow(icon: option.icon, title: option.title) { activate(option) }
        }
    }

    private func isDateOption(_ option: FilterOption) -> Bool {
        if case .date = option.kind { return true }
        return false
    }

    private func activate(_ option: FilterOption) {
        switch option.kind {
        case .field(let field):
            beginEditing(field)
        case .date:
            break   // handled by dateRow's own popover
        case .categories:
            store.showFilterMenu = false
            DispatchQueue.main.async { showCategoriesPopover = true }
        case .mutate(let mutate):
            set(mutate)
        case .showCategory(let cat):
            showCategory(cat)
        case .hideCategory(let cat):
            hideCategory(cat)
        }
    }

    /// "Date" / "Received date": a plain FilterMenuRow that opens a popover of
    /// relative windows. Using a Button (not a borderless Menu) keeps the
    /// icon/text column pixel-aligned with the other rows — the menu style
    /// insets its own label, which pushed this row left of the rest.
    private func dateRow(icon: String, title: String) -> some View {
        FilterMenuRow(icon: icon, title: title,
                      trailing: store.chips.dateWindow != nil ? "chevron.right" : nil) {
            datePopoverTitle = title
        }
        .popover(isPresented: Binding(
            get: { datePopoverTitle == title },
            set: { if !$0 { datePopoverTitle = nil } }
        ), arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(DateWindow.allCases, id: \.rawValue) { window in
                    FilterMenuRow(
                        icon: store.chips.dateWindow == window ? "checkmark" : "circle",
                        title: window.title
                    ) {
                        store.chips.dateWindow = window
                        datePopoverTitle = nil
                        store.showFilterMenu = false
                    }
                }
                if store.chips.dateWindow != nil {
                    Divider().padding(.vertical, 4)
                    FilterMenuRow(icon: "xmark.circle", title: "Anytime") {
                        store.chips.dateWindow = nil
                        datePopoverTitle = nil
                        store.showFilterMenu = false
                    }
                }
            }
            .padding(8)
            .frame(width: 180)
        }
    }

    /// Editor pane for text filters (From/To/Cc/Bcc/Subject) and Labels.
    @ViewBuilder
    private func fieldEditor(_ field: FilterField) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button { editingField = nil } label: {
                    Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Back")
                Text(field.title).font(.system(size: 12, weight: .semibold))
                if field == .from || field == .label {
                    Menu(fieldExclude ? "does not contain" : "contains") {
                        Button("contains") { fieldExclude = false }
                        Button("does not contain") { fieldExclude = true }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }

            if field == .label {
                Picker("", selection: bound.chips.labelId) {
                    Text("Any").tag(String?.none)
                    ForEach(allLabels, id: \.gmailLabelId) { label in
                        Text(label.name).tag(String?.some(label.gmailLabelId))
                    }
                }
                .labelsHidden()
                .onChange(of: store.chips.labelId) {
                    store.chips.labelName = allLabels.first { $0.gmailLabelId == store.chips.labelId }?.name
                    store.chips.labelExclude = fieldExclude
                }
            } else {
                TextField(field == .subject ? "Subject contains…" : "Name or address…",
                          text: $fieldDraft)
                    .onSubmit { apply(field) }
                if field == .from {
                    // Sender suggestions with favicons.
                    ForEach(store.contactSuggestions(for: fieldDraft, accountId: store.activeAccountId), id: \.email) { contact in
                        Button {
                            store.chips.senderContains = contact.email
                            store.chips.senderExclude = fieldExclude
                            store.showFilterMenu = false
                        } label: {
                            HStack(spacing: 6) {
                                FaviconView(email: contact.email)
                                Text.concat(
                                    Text(contact.name.isEmpty ? contact.email : contact.name),
                                    Text(contact.name.isEmpty ? "" : "  \(contact.email)")
                                        .foregroundColor(.secondary))
                                    .font(.system(size: 12)).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack {
                    Spacer()
                    Button("Apply") { apply(field) }
                        .controlSize(.small)
                        .disabled(fieldDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .padding(4)
    }

    private func beginEditing(_ field: FilterField) {
        switch field {
        case .from:
            fieldDraft = store.chips.senderContains
            fieldExclude = store.chips.senderExclude
        case .to: fieldDraft = store.chips.toContains
        case .cc: fieldDraft = store.chips.ccContains
        case .bcc: fieldDraft = store.chips.bccContains
        case .subject: fieldDraft = store.chips.subjectContains
        case .label: fieldExclude = store.chips.labelExclude
        }
        editingField = field
    }

    private func apply(_ field: FilterField) {
        let value = fieldDraft.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return }
        switch field {
        case .from:
            store.chips.senderContains = value
            store.chips.senderExclude = fieldExclude
        case .to: store.chips.toContains = value
        case .cc: store.chips.ccContains = value
        case .bcc: store.chips.bccContains = value
        case .subject: store.chips.subjectContains = value
        case .label: break
        }
        store.showFilterMenu = false
    }

    /// Mutate the chips and dismiss the popover.
    private func set(_ mutate: (inout FilterChips) -> Void) {
        mutate(&store.chips)
        store.showFilterMenu = false
    }

    private func showCategory(_ cat: String) {
        store.chips.category.show.insert(cat)
        store.chips.category.hide.remove(cat)
        store.showFilterMenu = false
    }

    private func hideCategory(_ cat: String) {
        store.chips.category.hide.insert(cat)
        store.chips.category.show.remove(cat)
        store.showFilterMenu = false
    }

    /// The mailbox on screen written as saved-view fields; nil when a saved
    /// view cannot express it (Trash, Drafts, a saved view…), which hides
    /// "Save as view…". A saved view is an inbox view unless these say so.
    private var savedViewBase: SavedViewBase.Fields? {
        let source: SavedViewBase.Source
        switch store.selectedView {
        case .inbox: source = .inbox
        case .account(let account): source = .account(account)
        case .promotions: source = .promotions
        case .social: source = .social
        case .starred: source = .starred
        case .allMail: source = .allMail
        case .sent: source = .sent
        case .label(let account, let labelId, let name):
            source = .label(account: account, labelId: labelId, name: name)
        case .snoozed, .important, .spam, .labels, .reminders, .drafts, .scheduled, .outbox,
             .trash, .saved:
            source = .unsupported
        }
        return SavedViewBase.fields(
            for: source,
            activeAccountId: store.activeAccountId,
            chipsLabelId: store.chips.labelId,
            chipsLabelName: store.chips.labelName,
            chipsLabelExclude: store.chips.labelExclude,
            chipsShowArchived: store.chips.showArchived,
            chipsCategoryShow: store.chips.category.show)
    }

    private func saveAsView() {
        guard let base = savedViewBase else { return }
        // The chips as the saved view needs them: the base mailbox folded in.
        var chips = store.chips
        chips.labelId = base.labelId
        chips.labelName = base.labelName
        chips.labelExclude = base.labelExclude
        chips.showArchived = base.showArchived
        chips.category.show = base.categoryShow
        var v = SavedView.empty()
        v.name = store.selectedView.title + " (filtered)"
        v.accountId = base.accountId
        // Structured fields keep the ViewEditor form usable; chipsJSON captures
        // the FULL filter set (to/cc/bcc, subject, date, calendar, exclude
        // modes…) so the saved view is lossless.
        v.labelId = chips.labelId
        v.unreadOnly = chips.unreadOnly
        v.starredOnly = base.starredOnly
        v.showArchived = chips.showArchived
        v.hasAttachmentOnly = chips.hasAttachmentOnly
        v.senderContains = chips.senderContains
        if chips.category.hide.isSuperset(of: SavedViewFold.promotionsAndSocial) {
            v.excludePromotions = true
        }
        if let cat = chips.category.show.first {
            v.category = cat
        }
        v.chipsJSON = try? JSONEncoder().encode(chips)
        store.showFilterMenu = false
        store.editingView = v
    }

    private func activeChip(_ title: String, remove: @escaping () -> Void) -> some View {
        ActiveFilterChip(title: title, remove: remove)
    }

    /// Any account whose latest pass failed or whose sign-in Google refuses.
    private var lastSyncFailed: Bool {
        store.syncHealth.anyFailed(
            accounts: store.accounts.map(\.id), needingReauth: store.accountsNeedingReauth)
    }

    /// Oldest last completed pass among the failing accounts only, so the
    /// failure line never borrows another account's fresh stamp.
    private var lastSyncOfFailing: Date? {
        store.syncHealth.failing(
            accounts: store.accounts.map(\.id), needingReauth: store.accountsNeedingReauth)
            .compactMap { store.lastSyncByAccount[$0] }.min()
    }

    private var lastSync: Date? {
        // Oldest last-sync across accounts (nil when none have synced).
        // Timestamps live on lastSyncByAccount, not on published Account rows.
        store.lastSyncByAccount.values.min()
    }

    private var allLabels: [LabelRow] {
        // Scoped to the account the sidebar is on; every account's labels
        // only in the unified (all-accounts) view.
        let labels = store.activeAccountId.map { store.userLabels(forAccount: $0) }
            ?? store.labelsByAccount.values.flatMap { $0 }
        var seen = Set<String>()
        // Dedupe by the account-scoped row id: raw Gmail label ids (Label_1, Label_9…)
        // collide across accounts and would silently drop labels.
        return labels.filter { seen.insert($0.id).inserted }.sorted { $0.name < $1.name }
    }

    /// A persistent toggle chip: highlighted while its filter is on.
    private func quickChip(_ id: String, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            chipLabelView(id)
        }
        .buttonStyle(.plain)
    }

    /// "Labels" dropdown chip: shows the active label filter, or opens a
    /// picker of all user labels.
    private var labelsChip: some View {
        Button {
            labelQuery = ""
            showLabelsPopover = true
        } label: {
            chipLabelView("labels")
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showLabelsPopover, arrowEdge: .bottom) {
            labelsPopover
        }
    }

    /// The Labels chip dropdown: a searchable, color-dotted list of the user's
    /// labels, a clear action when a filter is active, and a shortcut into the
    /// organizer (colors + drag ordering).
    private var labelsPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            SearchField(prompt: "Search labels", text: $labelQuery, compact: true)

            if store.chips.labelName != nil {
                FilterMenuRow(icon: "xmark.circle", title: "Clear label filter") {
                    store.chips.labelId = nil
                    store.chips.labelName = nil
                    showLabelsPopover = false
                }
                Divider()
            }

            let matches = filteredLabels
            if allLabels.isEmpty {
                Text("No labels yet")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else if matches.isEmpty {
                Text("No labels match “\(labelQuery)”")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(matches, id: \.id) { label in
                            labelFilterRow(label)
                        }
                    }
                }
                .frame(maxHeight: 260)
            }

            Divider()
            FilterMenuRow(icon: "slider.horizontal.3", title: "Organize labels…") {
                showLabelsPopover = false
                store.showLabelOrganizer = true
            }
        }
        .padding(10)
        .frame(width: 240)
    }

    /// One selectable label row: a colored dot, the name, and a check when it's
    /// the active filter.
    private func labelFilterRow(_ label: LabelRow) -> some View {
        let selected = store.chips.labelId == label.gmailLabelId
        let colors = store.labelColors(label.name, account: label.accountId)
        return Button {
            store.chips.labelId = label.gmailLabelId
            store.chips.labelName = label.name
            store.chips.labelExclude = false
            showLabelsPopover = false
        } label: {
            HStack(spacing: 8) {
                LabelDot(colors: colors, size: 9)
                Text(LabelSearch.highlighted(label.name, query: labelQuery))
                    .font(.system(size: 12.5)).lineLimit(1)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.accentForeground)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverTint()
    }

    private var filteredLabels: [LabelRow] {
        // Same per-token, locale-insensitive matching as the label picker.
        allLabels.filter { LabelSearch.matches($0.name, query: labelQuery) }
    }

    private func chipLabel(_ title: String, icon: String, active: Bool) -> some View {
        FilterChipLabel(title: title, icon: icon, active: active)
    }
}

/// Filter chip: icon rests muted and lights up on hover,
/// with a slightly brighter pill fill. Active chips stay accent-tinted and
/// only lift the fill so the blue doesn't fight the hover cue.
private struct FilterChipLabel: View {
    @Environment(\.mailAccent) private var accent
    let title: String
    let icon: String
    let active: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(iconColor)
            Text(title)
                .font(.caption)
                .foregroundStyle(textColor)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(fill, in: Capsule())
        .contentShape(Capsule())
        // Hover only — active/inactive toggles stay instant so keyboard and
        // programmatic flips don't fade.
        .animation(PMMotion.interactive, value: hovering)
        .onHover { hovering = $0 }
    }

    private var iconColor: Color {
        if active { return accent.foreground }
        // Rest muted → primary on hover: the "icons light up" feedback.
        return hovering ? .primary : .secondary
    }

    private var textColor: Color {
        if active { return accent.text }
        return hovering ? .primary : .secondary
    }

    private var fill: Color {
        if active {
            return accent.fill.opacity(hovering ? 0.22 : 0.16)
        }
        return Color.secondary.opacity(hovering ? 0.16 : 0.10)
    }
}

/// Removable filter pill (From/Date/…): same accent fill + hover lift as the
/// active Labels chip so the bar stays visually uniform.
private struct ActiveFilterChip: View {
    let title: String
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.accentText)
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                    .pmHitTarget(extra: 8)
            }
            .buttonStyle(PressScaleButtonStyle()).foregroundStyle(.secondary)
            .help("Remove filter")
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.accentFill.opacity(hovering ? 0.22 : 0.16), in: Capsule())
        .contentShape(Capsule())
        .animation(PMMotion.interactive, value: hovering)
        .onHover { hovering = $0 }
    }
}

/// Active Labels chip: colored dot + name, with the same hover fill lift as
/// `FilterChipLabel` so the filter bar feels uniform.
private struct ActiveLabelChipLabel: View {
    let name: String
    let colors: LabelColors
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            LabelDot(colors: colors, size: 8)
            Text(name).font(.caption)
        }
        .foregroundStyle(.accentText)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.accentFill.opacity(hovering ? 0.22 : 0.16), in: Capsule())
        .contentShape(Capsule())
        .animation(PMMotion.interactive, value: hovering)
        .onHover { hovering = $0 }
    }
}

/// Hover tint matching FilterMenuRow, for non-Button rows (the Date menus).
struct FilterRowHoverTint: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(hovering ? Color.primary.opacity(0.05) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5))
            .onHover { hovering = $0 }
    }
}

extension View {
    func hoverTint() -> some View { modifier(FilterRowHoverTint()) }
}

/// One row of the filter menu: icon + title, hover tint,
/// with an optional trailing glyph (e.g. a chevron for rows that open a
/// submenu).
struct FilterMenuRow: View {
    let icon: String
    let title: String
    var trailing: String? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(title).font(.system(size: 12.5))
                Spacer(minLength: 0)
                if let trailing {
                    Image(systemName: trailing)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(hovering ? Color.primary.opacity(0.05) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Local sender avatar for filter suggestions. Keep contact domains off the
/// network: sender suggestions should not silently query a third-party
/// favicon service.
struct FaviconView: View {
    let email: String

    var body: some View {
        Text(letter)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.accentText)
            .frame(width: 16, height: 16)
            .background(.accentFill.opacity(0.12), in: Circle())
    }

    private var letter: String {
        let local = email.split(separator: "@").first.map(String.init) ?? email
        return String(local.first ?? "?").uppercased()
    }
}

/// Pre-resolved label chip so rows don't hit `MailStore` during body eval:
/// the label's name and its display colors (Gmail's, or the local pick).
struct ThreadRowLabelChip: Equatable {
    let name: String
    let colors: LabelColors
}

/// Row strings computed once per layout pass (see `recomputeLayout`), not
/// per row body: HTML-entity decoding of subject/snippet, the sorted label
/// chips, and the VoiceOver label (which formats the date).
struct ThreadRowDisplay: Equatable {
    let subject: String
    let snippet: String
    /// Padlock and label: only with the build switch on.
    let isEncrypted: Bool
    /// The snippet is the "Encrypted message" stand-in: shown in italics.
    let snippetIsEncrypted: Bool
    /// The seal's text ("Latest message body signed by …") when the newest
    /// message's verified reading is the green "Body signed by …"
    /// (`PGPCenter.listSeals`); nil otherwise. Never with the padlock.
    let signedText: String?
    var isSigned: Bool { signedText != nil }
    let accessibilityLabel: String
    let labels: [ThreadRowLabelChip]

    /// `seals`: the messages whose verified reading earns the seal
    /// (`PGPCenter.listSeals`); the row takes it only for its newest one.
    init(thread: MailThread, labels: [ThreadRowLabelChip], seals: [PGPCenter.ListSealKey: String] = [:]) {
        subject = thread.subject.isEmpty ? "(no subject)" : thread.subject.decodingHTMLEntities()
        snippet = thread.snippet.decodingHTMLEntities()
        isEncrypted = PGPFeatures.isEnabled && thread.isEncrypted
        snippetIsEncrypted = isEncrypted && thread.snippet == Message.encryptedSnippet
        signedText = PGPDisplay.listSealText(for: thread, seals: seals)
        self.labels = labels
        let participants = thread.participants.isEmpty ? thread.fromDisplay : thread.participants
        var parts = [thread.isUnread ? "Unread" : "Read", participants,
                     thread.subject.isEmpty ? "No subject" : thread.subject]
        parts.append(thread.messageCount == 1
            ? "1 message" : "\(thread.messageCount) messages")
        if thread.hasAttachment { parts.append("Has attachment") }
        if isEncrypted { parts.append("Encrypted") }
        if let signedText { parts.append(signedText) }
        if thread.isStarred { parts.append("Starred") }
        if thread.isImportant { parts.append("Important") }
        if thread.reminderAt != nil { parts.append("Reminder set") }
        // Captures "today" at layout time; the list recomputes on
        // NSCalendarDayChanged, same as its date sections.
        parts.append(thread.lastDate.formatted(thread.lastDate.threadListFormat))
        accessibilityLabel = parts.joined(separator: ", ")
    }
}

/// Display + focus snapshot for one list row. Equatable so key-repeat can
/// skip body rebuilds for rows whose focus/check/content did not change.
struct ThreadRowModel: Equatable {
    let thread: MailThread
    /// Set by `FocusedThreadRow`, the only place that reads list focus.
    var isFocused: Bool
    let isChecked: Bool
    let multiSelectActive: Bool
    let category: String?
    let display: ThreadRowDisplay

    var userLabels: [ThreadRowLabelChip] { display.labels }
}

/// Dense row: one line in a wide list, Gmail's three in a narrow one
/// (`singleLineRow`, `wrappedRow`).
///
/// No `@EnvironmentObject` — observing MailStore made every ↓ re-render every
/// visible row. Actions arrive as closures; body skips when `model` is equal.
struct ThreadRow: View, Equatable {
    @AppStorage("fontScale") private var fontScale = 1.0
    @AppStorage(ListDensity.storageKey) private var densityRaw = ListDensity.comfortable.rawValue
    let model: ThreadRowModel
    let onToggleCheck: (Bool) -> Void
    let onOpenIfFocused: () -> Void
    let onStar: () -> Void
    let onToggleImportant: () -> Void
    let onArchive: () -> Void
    let onSnooze: () -> Void
    let onTrash: () -> Void
    let onToggleRead: () -> Void
    @AppStorage(ImportanceMarkers.markersKey) private var showMarkers = ImportanceMarkers.markersDefault
    @AppStorage(ImportanceMarkers.indicatorsKey) private var showIndicators = ImportanceMarkers.indicatorsDefault
    @State private var hovering = false
    /// `.increased` while the row is the emphasized selection.
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.mailAccent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    /// Three lines in a narrow list (`ThreadRowWrapping`).
    @Environment(\.threadRowWraps) private var wraps

    // Closures are deliberately excluded: a skipped body keeps the OLD
    // captures, which is safe only because they capture `store` (stable
    // reference) and `thread` — and `model.thread` is compared, so an equal
    // model implies an equal capture. Anything new a closure captures must be
    // mirrored in `model` or it will go stale. (@AppStorage/@State invalidate
    // through the dynamic-property path and are not gated by ==.)
    static func == (lhs: ThreadRow, rhs: ThreadRow) -> Bool {
        lhs.model == rhs.model
    }

    /// On the selected row, painted whatever the list's focus: the rule's
    /// white or black for every text and glyph of the row; nil elsewhere
    /// (AppKit already turns the usual colours white on its own emphasized
    /// highlight).
    private var ink: Color? {
        SelectionInk.color(selected: model.isFocused, prominence: prominence, accent: accent)
    }

    /// `normal`, or the selection ink at the same emphasis, as long as the
    /// dimmed ink still reaches 4.5:1 on the accent (else full strength).
    private func inked(_ normal: Color, emphasis: Double = 1) -> Color {
        guard let ink else { return normal }
        return ink.opacity(accent.palette(scheme: colorScheme).inkOpacity(emphasis))
    }

    private var metrics: ThreadListMetrics {
        ThreadListMetrics(density: .from(raw: densityRaw), fontScale: fontScale)
    }

    private var thread: MailThread { model.thread }
    private var isChecked: Bool { model.isChecked }
    /// Show checkboxes when hovering, checked, or any multi-select is active.
    private var showCheckbox: Bool {
        hovering || isChecked || model.multiSelectActive
    }

    var body: some View {
        Group {
            if wraps { wrappedRow } else { singleLineRow }
        }
        .padding(.vertical, metrics.rowVerticalPadding)
        .padding(.horizontal, 6)
        .background(hovering ? Color.primary.opacity(0.05) : .clear,
                    in: RoundedRectangle(cornerRadius: PMRadius.sm))
        .padding(.horizontal, -6)
        // No contentShape here: it hijacks the List row's click handling on
        // macOS, so clicking a thread would no longer select/open it.
        .onHover { hovering = $0 }
        .pmPointingHandCursor()
        // VoiceOver reads the row as one element with named actions. UI tests
        // (DREAMAIL_UI_ROW_BUTTONS=1 only) also need the buttons in the tree.
        .accessibilityElement(children: Self.exposesButtons ? .contain : .ignore)
        .accessibilityLabel(model.display.accessibilityLabel)
        .accessibilityAction(named: ThreadRowHoverAction.archive.title(
            isUnread: thread.isUnread, movesToInbox: movesToInbox), onArchive)
        .accessibilityAction(named: "Delete", onTrash)
        .accessibilityAction(named: thread.isStarred ? "Unstar" : "Star", onStar)
        .accessibilityAction(named: ImportanceMarkers.accessibilityLabel(important: thread.isImportant), onToggleImportant)
        .accessibilityAction(named: "Snooze", onSnooze)
        .accessibilityAction(named: ThreadRowHoverAction.toggleRead.title(isUnread: thread.isUnread), onToggleRead)
    }

    /// Wide list, one line:
    /// [check] [star] [dot] sender  subject  snippet…  [ai] [labels] [icons] date|actions
    private var singleLineRow: some View {
        HStack(alignment: .center, spacing: 8) {
            checkButton
            // Gmail's place for the star: first, before the sender.
            starButton
            importanceMarker
            unreadDot

            // Middle content: when this row is already selected (e.g. the
            // Superhuman-style pre-highlighted top row), List(selection:)
            // fires no onChange — a clear overlay requests an explicit open.
            // The overlay is mounted only while selected so it never steals
            // hits from unselected rows (a permanent contentShape + gesture
            // on this HStack hijacks List selection on macOS). Checkbox and
            // trailing hover actions stay outside and keep their own hits.
            HStack(spacing: 8) {
                sender
                    .frame(width: 168 * fontScale, alignment: .leading)

                Text.concat(subjectText, Text(verbatim: "  "), snippetText)
                    .font(.system(size: 14 * fontScale))
                    .lineLimit(1)
                    .accessibilityIdentifier("rowSubject")

                categoryPill

                Spacer(minLength: 8)
            }
            .modifier(OpenWhenFocused(isFocused: model.isFocused, open: onOpenIfFocused))

            // Fixed-height trailing area. Labels, paperclip and reminder stay
            // put; the date and the hover buttons share one fixed-width slot.
            HStack(spacing: 5) {
                labelChips
                statusIcons
                dateOrActions
            }
            // Match the visual icon size (~13pt + small pad). Hit expansion is
            // layout-neutral via pmHitTarget so rows stay dense.
            .frame(height: metrics.rowContentHeight)
            .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }

    /// Narrow list, Gmail's three lines:
    /// [check] [dot] sender                     [icons] date|actions
    ///               subject…                          [star]
    ///               snippet…                [ai] [labels]
    /// The star sits in the right column, centred on lines 2 and 3.
    private var wrappedRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: 8) {
                checkButton
                unreadDot
                sender
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(OpenWhenFocused(isFocused: model.isFocused, open: onOpenIfFocused))
                HStack(spacing: 5) {
                    statusIcons
                    dateOrActions
                }
                .frame(height: metrics.rowContentHeight)
                .animation(.easeOut(duration: 0.12), value: hovering)
            }
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    subjectText
                        .font(.system(size: 14 * fontScale))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityIdentifier("rowSubject")
                    HStack(spacing: 5) {
                        snippetText
                            .font(.system(size: 14 * fontScale))
                            .lineLimit(1)
                            // Gmail truncates the snippet, not the labels.
                            .layoutPriority(-2)
                            .accessibilityIdentifier("rowSnippet")
                        Spacer(minLength: 8)
                        categoryPill
                        labelChips
                    }
                    .frame(height: metrics.rowContentHeight)
                }
                // Under the sender, past the checkbox and the dot.
                .padding(.leading, 16 * fontScale + 8 + 7 + 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(OpenWhenFocused(isFocused: model.isFocused, open: onOpenIfFocused))
                starButton
                importanceMarker
            }
        }
    }

    /// Select toggle; shift-click selects a range.
    private var checkButton: some View {
        Button {
            let shift = NSEvent.modifierFlags.contains(.shift)
            onToggleCheck(shift)
        } label: {
            Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 14 * fontScale))
                .foregroundStyle(isChecked ? inked(accent.foreground) : inked(Color.secondary.opacity(0.55), emphasis: 0.7))
                .frame(width: 16 * fontScale, height: 16 * fontScale)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(showCheckbox ? 1 : 0)
        .help(isChecked ? "Deselect (x)" : "Select (x). Shift-click for a range.")
        .accessibilityIdentifier("rowCheck")
    }

    private var starButton: some View {
        Button(action: onStar) {
            Image(systemName: thread.isStarred ? "star.fill" : "star")
                .font(.system(size: 14 * fontScale))
                .foregroundStyle(thread.isStarred ? inked(.yellow) : inked(.secondary, emphasis: 0.8))
                .frame(width: 16 * fontScale, height: 16 * fontScale)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .help(thread.isStarred ? "Unstar" : "Star")
        .accessibilityLabel(thread.isStarred ? "Unstar" : "Star")
        .accessibilityIdentifier("rowStar")
    }

    /// Gmail's importance marker after the star, one marker for both
    /// settings (DEC-196): the tag, or with indicators on the personal
    /// level's chevrons (› to you and others, » to you only); filled blue
    /// when important, grey outline when not, and a click toggles IMPORTANT.
    /// Indicators without markers: grey chevrons only, as in Gmail. A fixed
    /// width keeps rows aligned when a conversation has no level.
    @ViewBuilder
    private var importanceMarker: some View {
        let level = showIndicators ? PersonalLevel(rawValue: thread.personalLevel) ?? .none : .none
        if showMarkers {
            let on = thread.isImportant
            Button(action: onToggleImportant) {
                ImportanceMarkerShape(filled: on, color: on ? inked(.blue) : inked(.secondary, emphasis: 0.8),
                                      level: level)
                    .frame(width: 17 * fontScale, height: 16 * fontScale)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .help(ImportanceMarkers.help(important: on, level: level))
            .accessibilityLabel(ImportanceMarkers.accessibilityLabel(important: on))
            .accessibilityValue(ImportanceMarkers.accessibilityValue(important: on, level: level))
            .accessibilityIdentifier("rowImportant")
        } else if showIndicators {
            Group {
                if level != .none {
                    ImportanceMarkerShape(filled: false, color: inked(.secondary, emphasis: 0.8), level: level)
                } else {
                    Color.clear
                }
            }
            .frame(width: 17 * fontScale, height: 16 * fontScale)
            .help(level.help ?? "")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(level.help ?? "")
            .accessibilityIdentifier("rowPersonalLevel")
        }
    }

    private var unreadDot: some View {
        Circle()
            .fill(thread.isUnread ? inked(accent.foreground) : .clear)
            .frame(width: 7, height: 7)
    }

    /// Participants and the message count.
    private var sender: some View {
        HStack(spacing: 4) {
            participantsText
                .font(.system(size: 14 * fontScale))
                .lineLimit(1)
                .accessibilityIdentifier("rowSender")
            if thread.messageCount > 1 {
                Text("\(thread.messageCount)")
                    .font(.system(size: 11.5 * fontScale).monospacedDigit())
                    .foregroundStyle(inked(.secondary, emphasis: 0.8))
            }
        }
    }

    private var subjectText: Text {
        Text(model.display.subject)
            .fontWeight(thread.isUnread ? .semibold : .medium)
            .foregroundColor(thread.isUnread ? inked(.primary) : inked(.primary.opacity(0.65), emphasis: 0.9))
    }

    private var snippetText: Text {
        Text(model.display.snippet)
            .italic(model.display.snippetIsEncrypted)
            .foregroundColor(inked(.secondary, emphasis: 0.8))
    }

    /// On-device AI triage bucket, once the thread has been sorted.
    @ViewBuilder private var categoryPill: some View {
        if let category = model.category {
            let tint = Color.aiCategory(category)
            let chrome = ThreadRowPillChrome.forFocused(model.isFocused)
            // AI palette is mid/dark semantic colors — white on the
            // system selection. On a selection painted in a custom
            // accent the tint could match it: the pill becomes an
            // outline in the selection ink.
            let fg: Color = ink ?? (chrome == .onSelection ? .white : tint)
            Text(category)
                .font(.system(size: 10.5 * fontScale, weight: .medium))
                .foregroundStyle(fg)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(ink == nil ? tint.opacity(chrome.fillOpacity) : .clear,
                            in: Capsule())
                .overlay {
                    if let ink { Capsule().strokeBorder(ink, lineWidth: 1) }
                }
                .fixedSize()
        }
    }

    /// User labels as Gmail-style chips: two, then "+N".
    @ViewBuilder private var labelChips: some View {
        HStack(spacing: LabelChipMetrics(fontSize: ThreadRowChipLayout.fontSize * fontScale).spacing) {
            ForEach(model.userLabels.prefix(2), id: \.name) { chip in
                labelPill(chip)
            }
        }
        // In a tight row the chips truncate before the date.
        .layoutPriority(-1)
        if model.userLabels.count > 2 {
            Text("+\(model.userLabels.count - 2)")
                .font(.system(size: 11 * fontScale).monospacedDigit())
                .foregroundStyle(inked(.secondary, emphasis: 0.8))
        }
    }

    /// Padlock, seal, paperclip and reminder bell, before the date.
    @ViewBuilder private var statusIcons: some View {
        if model.display.isEncrypted {
            // From the MIME structure alone, never a signature verdict.
            Image(systemName: "lock.fill")
                .font(.system(size: 11 * fontScale)).foregroundStyle(inked(.secondary, emphasis: 0.8))
                .help("Encrypted message")
                .accessibilityIdentifier("threadRowEncrypted")
        }
        if let signedText = model.display.signedText {
            // Only from a verified reading, never the MIME structure.
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 11 * fontScale)).foregroundStyle(inked(.secondary, emphasis: 0.8))
                .help(signedText)
                .accessibilityLabel(signedText)
                .accessibilityIdentifier("threadRowSigned")
        }
        if thread.hasAttachment {
            // Gmail: the hover actions take the paperclip's place too.
            Image(systemName: "paperclip")
                .font(.system(size: 12 * fontScale)).foregroundStyle(inked(.secondary, emphasis: 0.8))
                .opacity(hovering ? 0 : 1)
                .accessibilityHidden(hovering)
                .accessibilityIdentifier("rowAttachment")
        }
        if thread.reminderAt != nil {
            // Neutral like the paperclip: the glyph is the cue.
            Image(systemName: "bell.fill")
                .font(.system(size: 12 * fontScale)).foregroundStyle(inked(.secondary, emphasis: 0.8))
        }
    }

    /// The date and the hover buttons share one fixed-width slot. The date
    /// sets the slot's width when it is wider than the buttons (a prior-year
    /// date, a long locale, a large text size); `fixedSize` keeps it from
    /// being clipped.
    private var dateOrActions: some View {
        ZStack(alignment: .trailing) {
            Text(thread.lastDate, format: relativeFormat)
                .font(.system(size: 12 * fontScale).monospacedDigit())
                .foregroundStyle(inked(.secondary, emphasis: 0.8))
                .fixedSize()
                .frame(minWidth: ThreadRowActionLayout.actionsWidth(fontScale: fontScale),
                       alignment: .trailing)
                .opacity(hovering ? 0 : 1)
                // Out of the tree while the actions hold the slot, as they
                // are while the date shows.
                .accessibilityHidden(hovering)
                .accessibilityIdentifier("rowDate")
            HStack(spacing: ThreadRowActionLayout.spacing) {
                ForEach(ThreadRowHoverAction.allCases, id: \.self) { action in
                    hoverButton(action)
                }
            }
            .opacity(hovering ? 1 : 0)
            // Hidden buttons must not take clicks or VoiceOver focus.
            .allowsHitTesting(hovering)
            .accessibilityHidden(!hovering)
        }
    }

    /// Set only by the hover-actions UI tests. `.contain` changes the row's
    /// accessibility frame, which the section-spacing tests measure.
    private static let exposesButtons =
        ProcessInfo.processInfo.environment["DREAMAIL_UI_TEST"] == "1"
        && ProcessInfo.processInfo.environment["DREAMAIL_UI_ROW_BUTTONS"] == "1"

    private var participantsDisplay: String {
        thread.participants.isEmpty ? thread.fromDisplay : thread.participants
    }

    /// Gmail-style draft cue in the sender column: an orange "Draft"
    /// marker leads the participants ("Draft, Alice"); a thread whose only
    /// message is the draft shows just "Draft". Same orange as the detail
    /// pane's draft card. Concatenated Text so long names truncate at the
    /// tail and the marker never gets squeezed out.
    ///
    /// Uses denorm `inDrafts` (any live `DRAFT` without `TRASH`), not
    /// `labels.contains("DRAFT")`. The historical `labelIds` union keeps
    /// DRAFT from discarded compose attempts (`DRAFT TRASH`) forever, so
    /// the old check left "Draft, me .. Anna" after every discard.
    private var participantsText: Text {
        let names = Text(participantsDisplay)
            .fontWeight(thread.isUnread ? .semibold : .regular)
            .foregroundColor(thread.isUnread ? inked(.primary) : inked(Color.primary.opacity(0.65), emphasis: 0.9))
        let style = ThreadListDraftCue.showsMarker(
            inDrafts: thread.inDrafts,
            messageCount: thread.messageCount,
            participants: participantsDisplay)
        guard style != .none else { return names }
        let marker = Text("Draft").fontWeight(.medium).foregroundColor(inked(.orange))
        if style == .draftOnly { return marker }
        return Text.concat(marker, Text(", ").foregroundColor(inked(.secondary, emphasis: 0.8)), names)
    }

    /// Label chip in the label's Gmail color, solid, with the label's own text color.
    /// The surface it sits on (plain, the read-row wash, the selection
    /// highlight) decides whether it needs an outline. Never dimmed with the
    /// read row's text.
    private func labelPill(_ chip: ThreadRowLabelChip) -> some View {
        LabelPill(name: chip.name, colors: chip.colors, surface: pillSurface,
                  fontSize: ThreadRowChipLayout.fontSize * fontScale,
                  maxWidth: ThreadRowChipLayout.maxWidth * fontScale)
            .accessibilityIdentifier("rowLabelChip")
    }

    /// Checked rows (a 10% accent wash) count as plain content: the wash
    /// is too light to change which fills need an outline.
    private var pillSurface: LabelPillStyle.Surface {
        if model.isFocused { return .selection }
        return thread.isUnread ? .content : .readRow
    }

    /// The archive slot shows "Move to Inbox" (`InboxMove.offered`).
    private var movesToInbox: Bool { InboxMove.offered(for: thread) }

    private func hoverButton(_ action: ThreadRowHoverAction) -> some View {
        let isUnread = thread.isUnread
        let title = action.title(isUnread: isUnread, movesToInbox: movesToInbox)
        return Button {
            switch action {
            case .archive: onArchive()
            case .trash: onTrash()
            case .toggleRead: onToggleRead()
            case .snooze: onSnooze()
            }
        } label: {
            Image(systemName: action.symbol(isUnread: isUnread, movesToInbox: movesToInbox))
                .font(.system(size: ThreadRowActionLayout.iconSize * fontScale))
                .foregroundStyle(inked(.secondary, emphasis: 0.8))
                .padding(.horizontal, ThreadRowActionLayout.iconPaddingH)
                .padding(.vertical, ThreadRowActionLayout.iconPaddingV)
                // Dense row: expand hit without inflating the 18pt trailing strip.
                .padding(.vertical, metrics.hitExtraV)
                .contentShape(Rectangle())
                .padding(.vertical, -metrics.hitExtraV)
        }
        .buttonStyle(PressScaleButtonStyle())
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("rowAction.\(action.identifier(movesToInbox: movesToInbox))")
    }

    private var relativeFormat: Date.FormatStyle {
        thread.lastDate.threadListFormat
    }
}

/// A clear overlay that opens the row when it is already the selected one
/// (List(selection:) fires no change then). Mounted only while selected, so
/// it never steals hits from other rows.
private struct OpenWhenFocused: ViewModifier {
    let isFocused: Bool
    let open: () -> Void

    func body(content: Content) -> some View {
        content.overlay {
            if isFocused {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { open() }
            }
        }
    }
}

/// Categories popover: contains / does-not-contain mode,
/// a 2×2 grid of tappable category pills (all visible — no horizontal scroll),
/// and a clear action.
struct CategoriesPopover: View {
    @Environment(MailStore.self) var store

    private var filter: Binding<CategoryFilter> {
        Binding(get: { store.chips.category }, set: { store.chips.category = $0 })
    }

    /// Stable display order for the four Gmail categories.
    private static let categoryOrder = [
        "CATEGORY_PROMOTIONS",
        "CATEGORY_SOCIAL",
        "CATEGORY_UPDATES",
        "CATEGORY_FORUMS",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Categories")
                    .font(.system(size: 12, weight: .semibold))
                Menu(filter.wrappedValue.exclude ? "do not contain" : "contain") {
                    Button("do not contain") { filter.wrappedValue.exclude = true }
                    Button("contain") { filter.wrappedValue.exclude = false }
                }
                .menuStyle(.borderlessButton).fixedSize()
                .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
            }

            // 2×2 grid — every category is one click away, no chip strip to scroll.
            LazyVGrid(columns: [
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6),
            ], spacing: 6) {
                ForEach(CategoryRows.offered(Self.categoryOrder, shown: store.categoryRowsShown),
                        id: \.self) { cat in
                    categoryPill(cat)
                }
            }

            Divider()

            Button {
                filter.wrappedValue.show = []
                filter.wrappedValue.hide = []
            } label: {
                Label("Clear filter", systemImage: "xmark.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(width: 260)
    }

    private func categoryPill(_ cat: String) -> some View {
        let on = filter.wrappedValue.categories.contains(cat)
        let name = CategoryFilter.names[cat] ?? cat
        return Button {
            if on { filter.wrappedValue.categories.remove(cat) }
            else { filter.wrappedValue.categories.insert(cat) }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(Color.category(cat)).frame(width: 8, height: 8)
                Text(name)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 2)
                if on {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.accentForeground)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(on ? Color.category(cat).opacity(0.16)
                             : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(on ? Color.category(cat).opacity(0.45)
                                     : Color.primary.opacity(0.08),
                                  lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .help(on
              ? "Stop \(filter.wrappedValue.exclude ? "excluding" : "requiring") \(name)"
              : "\(filter.wrappedValue.exclude ? "Exclude" : "Require") \(name)")
    }
}

/// A thread row's list background: the read-row wash, the checked-row
/// accent wash, and the selected row's highlight (focused or not). Observes
/// list focus itself so `ThreadListSections` never rebuilds on ↓.
private struct ThreadRowBackground: View {
    @ObservedObject var focus: ListFocusState
    let threadId: String
    let checked: Bool
    let unread: Bool
    @Environment(\.mailAccent) private var accent

    var body: some View {
        // READ rows recede on a grey wash (adapts to dark mode); unread
        // rows sit on the plain background and pop.
        let base: Color = checked
            ? accent.fill.opacity(0.10)
            : (unread ? Color.clear : Color.primary.opacity(0.05))
        AccentSelectionBackground(selected: focus.id == threadId, accent: accent,
                                  unselected: base)
    }
}
