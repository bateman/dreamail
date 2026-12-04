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
struct SplitDividerHolder: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { HolderView() }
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

    private final class HolderView: NSView {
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
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            restore()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard window != nil, let split = splitView() else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSSplitView.willResizeSubviewsNotification, object: split, queue: .main
            ) { [weak self, weak split] notification in
                MainActor.assumeIsolated {
                    guard let self, let split else { return }
                    self.hold(split, notification)
                }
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
            // TEMPORARY probe log, removed before review.
            let probe = ProcessInfo.processInfo.environment["DREAMAIL_UI_TEST"] == "1"
            func positions() -> String {
                split.arrangedSubviews.map { "\($0.frame.minX)-\($0.frame.maxX)" }.joined(separator: " ")
            }
            if probe { NSLog("SplitDividerProbe hold: event %ld index %ld settled %ld views %@", Int(event.type.rawValue), index, Self.settled.contains(split) ? 1 : 0, positions()) }
            if !Self.settled.contains(split) {
                Self.settled.add(split)
                settling = true
                split.setPosition(split.arrangedSubviews[1].frame.maxX, ofDividerAt: 1)
                settling = false
                if probe { NSLog("SplitDividerProbe settled: views %@", positions()) }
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
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.restore() }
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
