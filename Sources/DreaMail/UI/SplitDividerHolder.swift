import SwiftUI
import AppKit

/// Keeps the far column's width while the user drags a divider of the
/// three-pane `NavigationSplitView`: during the drag the far column's holding
/// priority is raised above the drag's own (`dragThatCannotResizeWindow`,
/// 490), then put back. The columns' own priorities (260, 255, 250) sit below
/// it, so AppKit let a drag spill onto the column not next to the divider.
/// Acts only on a mouse drag of a divider: a collapse, a pane shown or
/// hidden, or a window move also post a resize with a divider index, without
/// a left-mouse event; a window resize or a layout pass posts none.
///
/// It also keeps the sidebar and list widths the user dragged, in the app's
/// own defaults, and sets them again when the split view appears: AppKit's
/// own autosave of the subview frames did not bring the list back on CI
/// (run 48045283454: saved 500 pt, back at the list's 420 pt minimum).
struct SplitDividerHolder: NSViewRepresentable {
    /// True while something else owns divider 1 (the Calendar panel has
    /// pushed the list): the saved widths are not applied then.
    var isDivider1Pushed: @MainActor () -> Bool = { false }

    func makeNSView(context: Context) -> NSView { HolderView(isDivider1Pushed: isDivider1Pushed) }
    func updateNSView(_ view: NSView, context: Context) {}

    /// The three-column split view a view of the list column sits in: its
    /// first ancestor `NSSplitView` with three arranged subviews. Shared
    /// with `SplitColumns`, which moves divider 1 for the Calendar panel.
    static func threeColumnSplit(above view: NSView) -> NSSplitView? {
        var ancestor = view.superview
        while let candidate = ancestor {
            if let split = candidate as? NSSplitView, split.arrangedSubviews.count == 3 { return split }
            ancestor = candidate.superview
        }
        return nil
    }

    /// The widths the user dragged: the sidebar's, and the list's between
    /// its two dividers. UserDefaults keys of the app's own domain.
    static let sidebarWidthKey = "splitSidebarWidth"
    static let listWidthKey = "splitListWidth"

    private final class HolderView: NSView {
        private let isDivider1Pushed: @MainActor () -> Bool

        init(isDivider1Pushed: @escaping @MainActor () -> Bool) {
            self.isDivider1Pushed = isDivider1Pushed
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { return nil }

        private var observer: NSObjectProtocol?
        private weak var controller: NSSplitViewController?
        /// The holding priorities before the drag, and the column held; non-nil
        /// while one is held.
        private var saved: (priorities: [NSLayoutConstraint.Priority], column: Int)?
        private var restoreWork: DispatchWorkItem?
        /// True while the first drag settles divider 1: its own resize is not a drag.
        private var settling = false
        /// Split views whose divider 1 was already settled by a first drag.
        private static let settled = NSHashTable<NSSplitView>.weakObjects()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            restoreWork?.cancel()
            #if DEBUG
            if let lagMonitor { NSEvent.removeMonitor(lagMonitor) }
            #endif
        }

        #if DEBUG
        /// UI-test build under `DREAMAIL_UI_TEST` only: how late the last
        /// mouse down and up in the split's window reached the app, as the
        /// split view's accessibility title. A drag whose mouse down arrives
        /// after the gesture's hold and move is lost (runs 47333173705,
        /// 47335145544); the divider tests print this when a drag does not
        /// move. Nothing is written to disk or to the log.
        private var lagMonitor: Any?
        private static let measuresInputLag = ProcessInfo.processInfo.environment["DREAMAIL_UI_TEST"] == "1"
            && UITestIdentity.isUITestBundle(Bundle.main.bundleIdentifier)

        private func measureInputLag(_ split: NSSplitView?) {
            if let lagMonitor { NSEvent.removeMonitor(lagMonitor) }
            lagMonitor = nil
            guard Self.measuresInputLag, let split else { return }
            var down = "-"
            lagMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) {
                [weak split] event in
                guard let split, event.window === split.window else { return event }
                let lag = Int(((ProcessInfo.processInfo.systemUptime - event.timestamp) * 1000).rounded())
                if event.type == .leftMouseDown { down = "\(lag)" }
                let up = event.type == .leftMouseUp ? "\(lag)" : "-"
                split.setAccessibilityTitle("input lag: mouse down \(down) ms, mouse up \(up) ms")
                return event
            }
        }
        #endif

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            restore()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            #if DEBUG
            measureInputLag(window == nil ? nil : splitView())
            #endif
            guard window != nil, let split = splitView() else { return }
            // The layout settles over a few passes at launch: set the saved
            // widths once it has, again a little later if it moved them.
            // shortcut: retries because the CI cause is unknown; replace with the first
            // didResizeSubviews after appear once it's known. The Calendar panel
            // opening at launch can measure before the first apply, and then its push
            // is not undone by a later one (skipped while listGave != 0).
            for delay in [0.0, 0.3, 0.9] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak split] in
                    MainActor.assumeIsolated {
                        if let self, let split { self.applySavedWidths(to: split) }
                    }
                }
            }
            observer = NotificationCenter.default.addObserver(
                forName: NSSplitView.willResizeSubviewsNotification, object: split, queue: .main
            ) { [weak self, weak split] notification in
                MainActor.assumeIsolated {
                    guard let self, let split else { return }
                    self.hold(split, notification)
                }
            }
        }

        /// Sidebar width and list width (between the dividers), or nil when
        /// the split is collapsed or not the three columns.
        private func widths(of split: NSSplitView) -> (sidebar: CGFloat, list: CGFloat)? {
            let views = split.arrangedSubviews
            guard views.count == 3, !split.isSubviewCollapsed(views[0]), !views[0].isHidden,
                  !split.isSubviewCollapsed(views[1]), !views[1].isHidden else { return nil }
            let sidebar = views[0].frame.maxX
            return (sidebar, SplitColumns.visibleList(split))
        }

        private func saveWidths(of split: NSSplitView) {
            guard let current = widths(of: split) else { return }
            UserDefaults.standard.set(Double(current.sidebar), forKey: SplitDividerHolder.sidebarWidthKey)
            // A list the Calendar panel has narrowed is not the user's width.
            if !isDivider1Pushed() {
                UserDefaults.standard.set(Double(current.list), forKey: SplitDividerHolder.listWidthKey)
            }
        }

        /// Sets divider 0, then divider 1, to the saved widths, each within the
        /// range the split view allows (as `SplitColumns.moveListDivider`: a
        /// position outside it pushed the other divider). Not during a drag
        /// or while the mouse is down (a window resize), nor while the
        /// Calendar panel has pushed the list. These moves are ours, not a
        /// user drag: `settling` keeps `hold` out.
        private func applySavedWidths(to split: NSSplitView, retry: Bool = true) {
            guard NSEvent.pressedMouseButtons & 1 == 0 else {
                if retry {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak split] in
                        MainActor.assumeIsolated {
                            if let self, let split { self.applySavedWidths(to: split, retry: false) }
                        }
                    }
                }
                return
            }
            let defaults = UserDefaults.standard
            guard saved == nil, window != nil, !isDivider1Pushed(),
                  let sidebar = defaults.object(forKey: SplitDividerHolder.sidebarWidthKey) as? Double,
                  let list = defaults.object(forKey: SplitDividerHolder.listWidthKey) as? Double,
                  let current = widths(of: split) else { return }
            func move(_ position: CGFloat, _ index: Int) {
                let clamped = min(max(position, split.minPossiblePositionOfDivider(at: index)),
                                  split.maxPossiblePositionOfDivider(at: index))
                settling = true
                split.setPosition(clamped, ofDividerAt: index)
                settling = false
            }
            if abs(current.sidebar - sidebar) >= 1 { move(CGFloat(sidebar), 0) }
            if let now = widths(of: split), abs(now.list - list) >= 1 {
                move(now.sidebar + split.dividerThickness + CGFloat(list), 1)
            }
        }

        private func splitView() -> NSSplitView? { SplitDividerHolder.threeColumnSplit(above: self) }

        private func hold(_ split: NSSplitView, _ notification: Notification) {
            guard !settling, let event = NSApp.currentEvent, event.window === split.window,
                  event.type == .leftMouseDown || event.type == .leftMouseDragged,
                  let index = notification.userInfo?["NSSplitViewDividerIndex"] as? Int,
                  index == 0 || index == 1,
                  let controller = split.delegate as? NSSplitViewController,
                  controller.splitViewItems.count == 3 else { return }
            // The first hold on a split squeezed the reading pane (macOS 27):
            // on its first drag, set divider 1 where it already is, so the
            // hold finds a settled layout. Never before the user drags.
            if !Self.settled.contains(split) {
                Self.settled.add(split)
                settling = true
                split.setPosition(split.arrangedSubviews[1].frame.maxX, ofDividerAt: 1)
                settling = false
            }
            // 1|2 holds the reading pane, 2|3 the sidebar.
            let column = index == 0 ? 2 : 0
            // Another divider within 0.3 s: put the other column back first.
            if let saved, saved.column != column { restore() }
            let items = controller.splitViewItems
            if saved == nil {
                saved = (items.map { $0.holdingPriority }, column)
                self.controller = controller
            }
            items[column].holdingPriority = NSLayoutConstraint.Priority(600)
            // The drag ends without a notification of its own: put the
            // priorities back shortly after the last drag step.
            restoreWork?.cancel()
            let work = DispatchWorkItem { [weak self, weak split] in
                MainActor.assumeIsolated {
                    self?.restore()
                    if let split { self?.saveWidths(of: split) }
                }
            }
            restoreWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }

        private func restore() {
            restoreWork?.cancel()
            restoreWork = nil
            defer { saved = nil; controller = nil }
            guard let saved, let items = controller?.splitViewItems,
                  saved.priorities.count == items.count else { return }
            for (item, value) in zip(items, saved.priorities) { item.holdingPriority = value }
        }
    }
}
